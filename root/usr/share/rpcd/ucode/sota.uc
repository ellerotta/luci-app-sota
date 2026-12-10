// SPDX-License-Identifier: MIT
// rpcd plugin: ubus object "sota", used by the LuCI view.

'use strict';

const core = loadfile('/usr/share/sota/core.uc')();

function guard(fn) {
	try {
		return fn();
	}
	catch (e) {
		return { ok: false, error: { code: 'internal', message: `${e.message}` } };
	}
}

const methods = {
	status: {
		call: () => guard(() => core.status())
	},
	profile: {
		call: () => guard(() => core.profile())
	},
	locations: {
		args: { refresh: false },
		call: (req) => guard(() => core.locations({ refresh: !!req.args.refresh }))
	},
	connect: {
		args: { gate_id: 0, refresh: false },
		call: (req) => guard(() => core.connect(req.args.gate_id, { refresh: !!req.args.refresh }))
	},
	disconnect: {
		call: () => guard(() => core.disconnect())
	},
	ping: {
		args: { target: 'all' },
		call: (req) => guard(() => core.ping(`${req.args.target ?? 'all'}`))
	},
	test_delay: {
		call: () => guard(() => core.test_delay())
	},
	select: {
		args: { outbound: 'auto' },
		call: (req) => guard(() => core.select(req.args.outbound))
	},
	rulesets: {
		call: () => guard(() => core.rulesets())
	},
	rulesets_update: {
		args: { force: false },
		call: (req) => guard(() => core.rules_update_bg(req.args.force ? 'force' : 'missing'))
	},
	logs: {
		args: { lines: 200 },
		call: (req) => guard(() => core.logs(req.args.lines))
	},
	settings_get: {
		call: () => guard(() => core.settings_get())
	},
	settings_set: {
		args: { values: {} },
		call: (req) => guard(() => core.settings_set(req.args.values))
	},
	set_key: {
		args: { key: 'key', force: false },
		call: (req) => guard(() => core.set_key(req.args.key, !!req.args.force))
	},
	brand_set: {
		args: { content: 'content' },
		call: (req) => guard(() => core.brand_set(req.args.content))
	},
	forget_key: {
		call: () => guard(() => core.forget_key())
	},
	podkop_disable: {
		call: () => guard(() => core.podkop_disable())
	}
};

return { sota: methods };
