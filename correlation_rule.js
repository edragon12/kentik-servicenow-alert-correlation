(function findCorrelatedAlerts(currentAlert) {
    var WINDOW_MINUTES = 30;
    var DOWN_POLICY = 'Are you Down';

    function isDown(alert) {
        // Type is a reference field: getValue() returns a sys_id, so compare the display name.
        var type = String(alert.type.getDisplayValue() || '').trim().toLowerCase();
        return type == DOWN_POLICY.toLowerCase();
    }

    function labels(alert) {
        try {
            return JSON.parse(alert.getValue('additional_info')) || {};
        } catch (e) {
            return {};
        }
    }

    var result = {};
    if (!isDown(currentAlert)) return JSON.stringify(result);
    var me = labels(currentAlert);
    if (!me.headend) return JSON.stringify(result);

    var since = new GlideDateTime();
    since.addSeconds(-60 * WINDOW_MINUTES);

    var myId = currentAlert.getUniqueValue();
    var primary = me.tier == 'core' ? myId : '';
    var others = [];

    var gr = new GlideRecord('em_alert');
    gr.addQuery('source', 'Kentik');
    gr.addQuery('state', '!=', 'Closed');
    gr.addQuery('sys_id', '!=', myId);
    gr.addQuery('sys_updated_on', '>=', since);
    gr.query();
    while (gr.next()) {
        if (!isDown(gr)) continue;
        var it = labels(gr);
        if (it.headend != me.headend) continue;
        if (it.tier == 'core') {
            if (!primary) primary = gr.getUniqueValue();
        } else {
            others.push(gr.getUniqueValue());
        }
    }

    if (me.tier == 'core') {
        if (others.length) result = { 'PRIMARY': [myId], 'SECONDARY': others };
    } else if (primary) {
        result = { 'PRIMARY': [primary], 'SECONDARY': [myId] };
    }
    return JSON.stringify(result);
})(currentAlert);
