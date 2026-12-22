# `host/` — what runs on the host

Back to the [index](README.md).

## [`preflight.func`](../host/preflight.func)

Optional host readiness checks. **Off by default** — they only run when
`ENABLE_PREFLIGHT=1` is set. They were extracted from the build UI and are not
part of a normal install.

## [`validate.func`](../host/validate.func)

`validate_mac_address`, `validate_vlan_tag`, `validate_mtu`.

These are here rather than in [`ui/`](../ui/) because whether an MTU is in range
or a MAC looks like a MAC does not depend on whether the host runs Proxmox VE or
Incus. Only what happens with the value afterwards does. `pve/vm-core.func` and
`incus/vm-core.func` both load this file directly.

## [`count.func`](../host/count.func)

`var_count=5` creates five containers or VMs from one run, on Proxmox VE and
Incus, with Default Settings only (or `mode=generated`, or `VM_UNATTENDED=1`):

```bash
var_count=5 bash -c "$(curl -fsSL https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/ct/debian.sh)"
```

The script runs once per instance, one after the other, each in its own
process. The first run asks its questions; the others get the same dialog
answers through a `whiptail` function that records and replays them by title and question.
Plain `read` prompts are asked every time.

- Hostnames are numbered: `debian-1` to `debian-5`.
- `var_ctid` / `VM_VMID` applies to the first one, the rest take the next free ID.
- A fixed MAC or static IP is refused; a range in `var_net` works.
- The first failure or cancel stops the run. What was created stays, and is listed.
- Any other settings mode creates one instance and says so.
- On Incus the instance name is numbered too; a name already taken gets another
  suffix (`debian-1-1`).

`var_count` is read from the environment, never from a `.vars` file.

## [`source-origin.func`](../host/source-origin.func)

`cs_confirm_source` asks before scripts from outside community-scripts run on a
host; inside a container and on unattended runs it only prints a note. It goes
by `COMMUNITY_SCRIPTS_URL`, so a copy that keeps our URL or brings its own
engine is not noticed. `COMMUNITY_SCRIPTS_ALLOW_UNOFFICIAL=1` skips it.

`cs_git_remote_to_raw_base` and `cs_detect_origin_from_git`: turn a checkout's
own git remote and branch into a raw content base, so working in a fork or on a
branch picks itself up without any configuration. Loaded by
[`core/build.func`](../core/build.func) when running from a local checkout.

GitHub remotes only — the SSH, HTTPS and `git@` forms all map. Anything else
returns non-zero, which the caller reads as "no origin detected" and falls
through to the defaults. A checkout hosted elsewhere still works; it just needs
`COMMUNITY_SCRIPTS_URL` set by hand, because that is a plain base URL and the
loader never inspects the host.

CT scripts do not source this directly.
