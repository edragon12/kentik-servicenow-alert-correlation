# Kentik → ServiceNow alert correlation

When a head-end switch goes down, every device behind it usually raises its own Kentik **"Are you Down"** alert, so one failure shows up as many alerts. This project sends those Kentik alerts to ServiceNow Event Management and adds one ServiceNow rule that groups them: the head-end switch becomes the **primary** alert, and the alerts from the devices behind it become **secondary** alerts nested under it. Kentik sends the alerts straight to ServiceNow through a custom webhook, so there is no middleware in between.

## How it works

![Flow diagram: the head-end switch, router and access point are polled by the Kentik "Are you Down" alert policy. The policy notifies a Kentik custom webhook channel, which adds the headend and tier labels and posts the events over HTTPS with Basic auth to the ServiceNow Event API at /api/global/em/jsonv2. ServiceNow creates one alert per device, and the correlation rule groups alerts with the same head-end into one primary alert for the switch with the router and access point as secondary alerts.](docs/images/flow-overview.svg)

1. **Labels on the devices.** Each Kentik device carries labels that say which head-end it belongs to (`headend:<name>`) and whether it is the head-end (`tier:core`) or behind it (`tier:dist`).
2. **Kentik notices the outage.** The "Are you Down" alert policy raises an alert for each device that stops responding, and notifies the custom webhook channel.
3. **The webhook formats the event.** The channel's template copies the `headend` and `tier` values into the event and posts it to the ServiceNow Event API.
4. **ServiceNow groups the alerts.** ServiceNow creates one alert per device. The correlation rule finds open "Are you Down" alerts with the same `headend` and makes the `tier:core` alert the primary.

![Illustration, not a screenshot, of a ServiceNow alert list. Before: three separate "Are you Down" alerts for edge-rtr-01, access-ap-01 and core-sw-01. After: the core-sw-01 alert is the primary, expanded to show the edge-rtr-01 and access-ap-01 alerts indented under it as secondary alerts.](docs/images/before-after-alerts.svg)

![Decision flow of the correlation rule. It groups an alert only if its Type is "Are you Down" and it has a headend. It then looks for other open Kentik "Are you Down" alerts with the same headend updated within WINDOW_MINUTES. A head-end (tier:core) alert becomes the primary with the downstream alerts as secondary. A downstream alert becomes secondary under a matching tier:core alert. In every other case the alert is left alone.](docs/images/rule-decision.svg)

The order in which the alerts arrive does not matter. If a downstream alert arrives before the head-end alert, it is attached when the head-end alert arrives.

## Before you start

Check that you have all of these:

- [ ] A ServiceNow instance where you can activate plugins and create users and rules. A free Personal Developer Instance (PDI) from [developer.servicenow.com](https://developer.servicenow.com) is enough for a lab.
- [ ] Administrator rights in that instance, to activate the Event Management plugin and create a user.
- [ ] A Kentik account with administrator rights. Only administrators can create labels, notification channels and edit alert policies.
- [ ] A Kentik "Are you Down" alert policy (or another device-down policy) that covers the head-end and the devices behind it. Write down its exact name.
- [ ] The head-end device and the devices behind it, already monitored by Kentik.
- [ ] A computer with `bash`, `curl` and `python3` to run the test sender, and optionally Node.js to run the local simulation.
- [ ] A copy of this repository on that computer.

> Menu and field names can differ slightly between ServiceNow releases and between Kentik portal versions. If a name here does not match what you see, look for the closest name.

## Contents

| File | Purpose |
| --- | --- |
| `correlation_rule.js` | The ServiceNow advanced alert correlation rule script |
| `kentik_servicenow_event.json.tmpl` | The Kentik custom webhook body (Go template) that turns Kentik alerts into ServiceNow events |
| `send_test_events.sh` | Sends three fake "Are you Down" events to ServiceNow (router and access point as `dist`, switch as `core`) |
| `test_rule.js` | Local Node.js simulation of the correlation rule |
| `docs/images/` | The diagrams used in this README |
| `.gitignore` | Keeps local settings, secrets and output out of git |

## Step-by-step setup

### Part 1: ServiceNow developer instance and Event Management

**Step 1. Get a ServiceNow instance.**

Sign in at [developer.servicenow.com](https://developer.servicenow.com) and request or start a Personal Developer Instance. Write down the instance URL, which looks like `https://<instance>.service-now.com`.

*You should see:* the instance opens and you can sign in to it.

**Step 2. Activate Event Management.**

Activate the **Event Management** plugin on the instance. You can include its demo data if you want sample rules to compare with.

*You should see:* the application navigator lists Event Management items, such as **All Alerts**.

### Part 2: Integration user

**Step 3. Create a user for Kentik.**

Create a new ServiceNow user that Kentik will use to post events, for example with the user name `kentik_events`. Do not reuse your admin account.

*You should see:* the new user in the user list.

**Step 4. Give the user the integration role.**

Add the **`evt_mgmt_integration`** role to that user, and set a password for it. Keep the password somewhere safe; you will enter it in Kentik and when running the test sender.

*You should see:* `evt_mgmt_integration` in the user's roles.

### Part 3: Kentik device labels

The rule groups alerts by labels on the Kentik devices. The labels travel with each alert.

| Label | Put it on | Used by the rule? | Meaning |
| --- | --- | --- | --- |
| `headend:<name>` | The head-end and every device behind it | Yes | Which head-end the device depends on. The value must be identical for the whole group, for example `headend:core-sw-01`. |
| `tier:core` | The head-end | Yes | This device's alert becomes the primary. |
| `tier:dist` | Devices one hop behind the head-end | Yes, as "not core" | These alerts become secondary alerts. |
| `tier:access` | Devices two or more hops behind the head-end | Yes, as "not core" | Also become secondary alerts. Any tier other than `core` counts as downstream. |
| `parent:<name>` | Devices behind the head-end | No | The upstream neighbor one hop closer to the head-end. Useful for reading the topology. |
| `site:<name>` | Any device | No | An optional site tag. |

![Worked example of labels. The head-end switch core-sw-01 at 192.0.2.10 has headend:core-sw-01, tier:core and site:site-a. The router edge-rtr-01 at 192.0.2.20 and the access point access-ap-01 at 192.0.2.30 each have headend:core-sw-01, tier:dist, parent:core-sw-01 and site:site-a. The switch access-sw-02 at 192.0.2.40, two hops away, has headend:core-sw-01, tier:access, parent:edge-rtr-01 and site:site-a.](docs/images/labels-example.svg)

In this example all four devices share `headend:core-sw-01`, so their "Are you Down" alerts form one group. Only `core-sw-01` has `tier:core`, so its alert is the primary. `parent:` and `site:` are not read by the rule.

**Step 5. Create the labels.**

In Kentik, open **Settings » Labels**. For each label in the table that you need, type the name (for example `headend:core-sw-01`) and click **Add Label**.

*You should see:* each label in the labels list.

**Step 6. Put the labels on the head-end.**

Open **Settings » Networking Devices** and click **Edit** for the head-end device. On the **General** tab, click the **Labels** field and choose `headend:<name>`, `tier:core` and, if you use it, `site:<name>`. Click **Save**.

*You should see:* the labels under the device name in the device list.

**Step 7. Put the labels on each device behind the head-end.**

Repeat Step 6 for every downstream device, choosing `headend:<same name>`, `tier:dist` (or `tier:access`) and optionally `parent:<name>` and `site:<name>`.

*You should see:* every device in the group showing the same `headend:` label.

> Instead of labeling by hand, you can use `kentik_label_sync.py` from the separate Grafana topology repository. It works out the `headend:`, `tier:`, `parent:` and `site:` labels from CDP/LLDP neighbor data and writes them to the matching Kentik devices.

### Part 4: Kentik custom webhook channel

**Step 8. Open the notification channels.**

In Kentik, open **Settings » Notifications** and click **Add Notification Channel**.

*You should see:* the Add Notification Channel dialog.

**Step 9. Name the channel and choose its type.**

Enter a **Name**, for example `ServiceNow Events`. Leave **Status** enabled. Set **Type** to **Custom Webhook**.

*You should see:* the custom webhook fields: **URL**, **Custom Headers** and **Custom Template**.

**Step 10. Enter the ServiceNow URL.**

In **URL**, enter:
```text
https://<instance>.service-now.com/api/global/em/jsonv2
```
Replace `<instance>` with your instance name.

**Step 11. Add the Basic authentication header.**

Kentik custom webhooks send authentication as a custom header. On your computer, create the header value from the integration user's name and password:
```bash
read -r -s -p "Integration user password: " PW; echo
printf '%s' "kentik_events:$PW" | base64 -w0; echo
unset PW
```
In Kentik, add a **Custom Header** named `Authorization` with the value `Basic ` followed by the text that the command printed (note the space after `Basic`).

*You should see:* one custom header, `Authorization: Basic <encoded text>`.

**Step 12. Paste the template.**

Open `kentik_servicenow_event.json.tmpl` from this repository, copy all of it, and paste it into **Custom Template**.

*You should see:* the whole template in the field, starting with `{` and `"records": [`.

**Step 13. Save the channel.**

Click **Add Notification Channel**.

*You should see:* the new channel in the Notification Channels list with Status enabled.

What the template sends: `source` is `Kentik`, `node` is the device name, `type` is the Kentik alert policy name, `message_key` is the Kentik alarm ID (so a clear updates the same alert), and `additional_info` is a JSON string with `headend`, `tier` and the full label list. Severity is mapped as: critical → 1, severe or major → 2, minor → 3, anything else → 4, and a cleared alert → 0.

### Part 5: Attach the channel to the alert policy

**Step 14. Open the policy.**

Open **Settings » Alert Policies**, click the vertical dots at the right of the "Are you Down" policy's row, and choose **Edit Policy**.

*You should see:* the policy settings.

**Step 15. Check that the policy is enabled and covers the devices.**

Make sure the policy is enabled. Check its data sources (for an NMS policy, **Edit Devices** in the dataset settings) and make sure the head-end and all downstream devices are included. If the scope is limited by site, devices without a site are left out; include them by label instead, for example `headend:core-sw-01`.

**Step 16. Add the channel.**

On the policy's **Activate & Clear** settings, add `ServiceNow Events` under **Notification Channels**, so Kentik notifies ServiceNow both when the alert activates and when it clears. Note the activation and clearance delays.

*You should see:* `ServiceNow Events` listed as a notification channel of the policy.

**Step 17. Save the policy.**

Click **Save**.

*You should see:* the policy list again.

**Step 18. Check the policy name.**

Compare the policy's name with `DOWN_POLICY` at the top of `correlation_rule.js` (default `Are you Down`). They must match, ignoring upper and lower case. If they differ, see [Changing the policy name and time window](#changing-the-policy-name-and-time-window).

### Part 6: ServiceNow alert correlation rule

**Step 19. Open the correlation rules.**

In ServiceNow, go to **Event Management → Rules → Alert Correlation Rules** and click **New**.

*You should see:* an empty correlation rule form.

**Step 20. Fill in the rule.**

Enter:

| Field | Value |
| --- | --- |
| Name | `Kentik head-end grouping` |
| Active | Checked |
| Type | **Advanced** (script) |
| Filter | `Source` `is` `Kentik` |
| Order | A low number, for example `100`, so this rule runs before broader rules |

**Step 21. Paste the script.**

Copy all of `correlation_rule.js` and paste it into the rule's script field, replacing any starter code.

*You should see:* the script, starting with `(function findCorrelatedAlerts(currentAlert)`.

**Step 22. Save the rule.**

Save the rule.

*You should see:* `Kentik head-end grouping` in the list of alert correlation rules, marked active.

### Part 7: Send fake events

The test sender posts three events shaped like the ones the Kentik webhook sends, so you can test the grouping without an outage.

**Step 23. Optional: run the local simulation.**

On a computer with Node.js, in the repository folder:
```bash
node test_rule.js
```

*You should see:* `all pass`. It checks all six arrival orders, and that alerts of another type, a lone downstream alert, and a different head-end are not grouped.

**Step 24. Set the ServiceNow address and user.**

```bash
export SNOW_URL=https://<instance>.service-now.com
export SNOW_USER=kentik_events
```
Optional settings: `HEADEND_NODE` (default `core-sw-01`), `DIST_NODE_1` (`edge-rtr-01`), `DIST_NODE_2` (`access-ap-01`), `HEADEND_LABEL` (defaults to `HEADEND_NODE`) and `POLICY_NAME` (default `Are you Down`).

**Step 25. Preview the payload.**

```bash
DRY_RUN=1 ./send_test_events.sh 2
```

*You should see:* three records with `"type": "Are you Down"`, `"severity": "2"`, and `headend` and `tier` in `additional_info`. Nothing is sent.

**Step 26. Send the three events.**

```bash
./send_test_events.sh 2
```
Enter the integration user's password when curl asks for it.

*You should see:* a JSON response from ServiceNow, not an error such as "User is not authenticated".

### Part 8: Verify

**Step 27. Open the alert list.**

In ServiceNow, go to **Event Management → All Alerts**.

*You should see:* one new alert for `core-sw-01` with Source Kentik. The default list hides secondary alerts, so the other two may not be visible as separate rows.

**Step 28. Expand the primary alert.**

Expand the `core-sw-01` alert to show its secondary alerts.

*You should see:* the `edge-rtr-01` and `access-ap-01` alerts under it, as in the "After" picture above.

**Step 29. Check the labels arrived.**

Open one of the alerts and look at **Additional information**.

*You should see:* JSON such as `{"headend": "core-sw-01", "tier": "dist", ...}`.

**Step 30. Optional: check that a downstream alert arriving first is grouped.**

Clear the test alerts with Step 31 first. Then send only the downstream alerts, then the head-end alert:
```bash
./send_test_events.sh 2 children
./send_test_events.sh 2 core
```

*You should see:* the same grouping, with `core-sw-01` as the primary.

**Step 31. Clear the fake alerts.**

```bash
./send_test_events.sh 0
```

*You should see:* the test alerts close. Whether grouped alerts close automatically on clear has not been confirmed (see [Status](#status)); close any that stay open by hand.

### Part 9: Optional real outage test

**Step 32. Make the devices unreachable.**

In a lab, make the head-end and the devices behind it unreachable from the Kentik poller at the same time. Do not run the label sync script during the test, because it could change the labels.

*You should see:* after Kentik's polling interval and the policy's activation delay, "Are you Down" alerts for all of them in Kentik.

**Step 33. Check ServiceNow.**

Open **Event Management → All Alerts**.

*You should see:* one primary alert for the head-end, with the downstream alerts as secondary alerts under it. If you see separate alerts, open one and check **Additional information** for the labels, then see [Troubleshooting](#troubleshooting).

### Part 10: End the outage and clean up

**Step 34. Restore the devices.**

Undo whatever made the devices unreachable.

*You should see:* the devices reachable again, and the Kentik alerts clear after the next polls and the clearance delay.

**Step 35. Check ServiceNow after recovery.**

Look at the grouped alerts again.

*You should see:* ideally, all of them closed. This has not been confirmed, so close any alert that stays open by hand and note what happened.

**Step 36. Clean up the test alerts.**

Close any remaining fake test alerts. The test events use their own message keys (`group-test-<node>-<policy>`), so they never update alerts from real Kentik notifications.

## Changing the policy name and time window

Both settings are at the top of `correlation_rule.js`:

```javascript
var WINDOW_MINUTES = 30;
var DOWN_POLICY = 'Are you Down';
```

**To use a policy with a different name:**
1. Change `DOWN_POLICY` to the exact name of your Kentik policy.
2. Paste the updated script into the correlation rule in ServiceNow and save it.
3. When you run the test sender, set the same name: `POLICY_NAME="<your policy name>" ./send_test_events.sh 2`.

**To change how far apart alerts can be and still group:**
1. Change `WINDOW_MINUTES`. The rule looks back this many minutes, based on each alert's last update time (`sys_updated_on`).
2. Paste the updated script into the correlation rule and save it.

A larger window groups alerts that arrive further apart; a smaller one keeps unrelated outages apart.

## Troubleshooting

| Problem | What to check |
| --- | --- |
| I see only the head-end alert, not the other devices. | The default alert list hides secondary alerts. Expand the primary alert's row to see them. |
| I created or changed the rule, but existing alerts were not grouped. | Correlation rules run only for new alerts, or alerts that change from closed or flapping to open or reopened. Clear the test alerts and send them again. |
| Alerts are grouped by a different rule, or not by this one. | Rules are applied in **Order**, lowest first, and the first rule that groups an alert decides. An alert can have only one primary. Give this rule a low Order and check that no other active rule matches Source Kentik with a lower Order. |
| Nothing is grouped, although the type looks right. | On the alert table, **Type** is a reference field: `getValue('type')` returns an ID, not the name. The rule therefore compares `type.getDisplayValue()`. If you edit the script, keep that. |
| Nothing is grouped, and **Additional information** has no `headend`. | Labels are missing. Check that the devices have `headend:` and `tier:` labels (Steps 5–7), and that the channel uses the template from this repository (Step 12). An alert without a `headend` is never grouped. |
| Nothing is grouped, and the labels are present. | The policy name must match `DOWN_POLICY`. Compare the alert's **Type** with `DOWN_POLICY` in the script. The comparison ignores case and surrounding spaces, but not other differences in spelling. |
| Downstream alerts are separate, and the head-end has no alert. | Expected: downstream alerts are grouped only when a `tier:core` alert with the same head-end is open. |
| The test sender gets "User is not authenticated". | Check `SNOW_USER`, the password, and that the user has the `evt_mgmt_integration` role. |
| No Kentik alerts arrive in ServiceNow. | Check the channel URL, the `Authorization` header (Step 11), that the channel is enabled, and that it is attached to the policy (Step 16). |

## Status

- The current, policy-filtered rule (`correlation_rule.js`) grouped three real Kentik "Are you Down" alerts (head-end switch, router and access point) under the switch in a live ServiceNow developer instance on December 22, 2026. The Kentik webhook delivered those alerts directly to ServiceNow using Basic authentication, as in Step 11. The rule also passes the local simulation (`test_rule.js`).
- That unrelated alert types stay ungrouped has only been checked in the simulation.
- **Automatic closing on clear is not confirmed.** It has not been verified that clearing the Kentik alerts closes the grouped ServiceNow alerts, including the secondary alerts.

## Limits

- **Head-end required.** Downstream alerts are grouped only when a `tier:core` alert with the same head-end is open inside the window. If only downstream devices fail, their alerts stay separate.
- **Time window uses last update.** The window is measured on `sys_updated_on`, so an alert that keeps being updated stays eligible for grouping longer than one that does not.
- **Labels must reach ServiceNow.** If labels are missing from the Kentik payload or out of date, alerts are not grouped or are grouped wrongly.
- **Several head-ends.** Each head-end needs its own `headend:` value. If more than one open `tier:core` alert shares a head-end, a downstream alert is attached to the first one found.
- **Lab scale.** Tested only with three devices.

## Glossary

| Term | Meaning |
| --- | --- |
| Event Management | The ServiceNow application that receives events from monitoring tools and turns them into alerts. |
| Event | One message sent to ServiceNow, for example "edge-rtr-01 is down". |
| Alert | The record ServiceNow creates or updates from events for the same problem. |
| Primary alert | The main alert of a group, here the head-end's alert. |
| Secondary alert | An alert grouped under a primary alert. Also called a child alert. |
| Alert correlation rule | A ServiceNow rule that decides which alerts are primary and which are secondary. An **Advanced** rule uses a script. |
| Head-end | The upstream device that other devices depend on, here the switch `core-sw-01`. |
| Label | A text tag on a Kentik device, such as `tier:core`. |
| Notification channel | A Kentik destination for alert notifications, here a custom webhook. |
| Custom webhook | A Kentik notification channel that posts a payload you define with a Go template to a URL. |
| Alert policy | A Kentik rule that decides when to raise an alert, here "Are you Down". |
| Basic authentication | A user name and password sent in the HTTP `Authorization` header. |
| `message_key` | The identifier ServiceNow uses to match a clear to the alert it opened. |
