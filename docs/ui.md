# `ui/` — the whiptail wizard

Back to the [index](README.md).

Source [`build-ui.func`](../ui/build-ui.func). It sources the four parts below
in a fixed order; loading a part on its own will not work, because they depend
on each other and on [`core/core.func`](../core/core.func).

The wizard is shared by both platforms. A backend overrides the storage,
network and create hooks rather than shipping its own wizard.

## [`build-ui.func`](../ui/build-ui.func)

The loader, plus `variables` and `maxkeys_check`. It also decides whether the
optional preflight checks run — they are off unless `ENABLE_PREFLIGHT=1`.

## [`validate.func`](../ui/validate.func)

Input validation: `validate_container_id`, `validate_hostname`,
`validate_ip_address`, `validate_ipv6_address`, `validate_gateway_ip`,
`validate_gateway_in_subnet`, `validate_bridge`, `validate_sdn_vnet`,
`validate_timezone`, `validate_tags`. Also the IP-range helpers (`ip_to_int`,
`int_to_ip`, `resolve_ip_from_range`) used when a range is given instead of a
fixed address.

MAC, VLAN and MTU are not here — they do not depend on the platform, so they
live in [`host/validate.func`](../host/validate.func).

## [`defaults.func`](../ui/defaults.func)

Where settings come from and where they are kept: storage selection, the
global and per-app `.vars` files, app defaults, and the diff shown when a
saved default no longer matches what the script wants.

`default.vars` takes the keys in `VAR_WHITELIST`, each one validated. An app's
own `defaults/<app>.vars` also takes the app's own settings (any other `var_*`)
as they are, since only the script knows what they mean. Keys in
`VAR_RESERVED` are never read from a file. Saving app defaults keeps the app's
own settings, but never takes the keys in `VAR_PER_RUN` from the current run.

User Defaults can have named sets beside `default.vars`:
`mydefaults/<name>.vars`, for a second VLAN or another bridge. A set holds only
what differs. It loads first and `default.vars` fills in the rest, so the order
is environment, set, `default.vars`, built-ins; an empty value (`var_vlan=`)
switches a `default.vars` setting off. Each set is its own entry in the install
menu, and `var_defaults=<name>` picks one without the menu (it implies
`mode=mydefaults`). `default` is `default.vars` itself. A name that has no file
stops the run instead of falling back, because the container would land on the
wrong network. Settings > Edit User Defaults creates, edits and deletes sets.

Two sets are read, the first two file names in order, so a host has three User
Defaults at most. That gives each a mode that does not depend on its name:
`mode=mydefaults` is `default.vars`, `mode=mydefaults2` the first set,
`mode=mydefaults3` the second. A set's title in the menus is
`var_defaults_name="VLAN 20"` in its file, up to 50 characters; without it the
file name is shown. The title is never a container setting.

## [`advanced.func`](../ui/advanced.func)

`advanced_settings` — one function, the full interactive configuration path.

## [`menu.func`](../ui/menu.func)

The entry points and the menus:

- `start` — the first screen, and what a CT script reaches through `build.func`
- `install_script` — default / advanced / settings selection, then the build
- `settings_menu`, `diagnostics_menu`

`install_script` also backgrounds the `pvesh get /cluster/nextid` call so it overlaps
with the checks that follow, and falls back to a foreground call if that
returns nothing.
