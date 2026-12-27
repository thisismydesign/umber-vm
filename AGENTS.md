# ferrumbase-vm

Self-hosted Ferrumbase, one VM per project, on a VPS. The VM is the boundary between production data and everything else on the host.

## Docs

- `README.md` — what it is, how to create, expose, deploy to and operate a VM.
- `AGENTS.md` — how to work here.

## Layout

```
host/                    run on the VPS: create a VM, deploy a release into it
vm/                      pushed into the VM as /opt/ferrumbase-vm: setup, deploy, exposure, the service, PostgreSQL's settings
test/vm.sh               creates `ferrumbase-test`, tries what the README promises, deletes it; CI runs it on every push
test/release/            a stand-in for Ferrumbase, whose binary CI cannot fetch
release/                 what to deploy; gitignored
.env.<vm>                local copy of a VM's secrets; gitignored
```

## Rules

- MUST NOT read `.env*`, a VM's `/etc/ferrumbase/env` or its backups; they hold production secrets. `ferrumbase-test`'s are its own.
- MUST NOT create, delete, resize or expose a VM without instruction; each touches production. A disposable one to test a change is fine: name it `ferrumbase-test`, leave its Tailscale login unapproved, delete it, `ferrumbase-test-neighbour` and `~/.ssh/ferrumbase-test-ci*` after.
- Changes to what runs inside a VM MUST go through `vm/` so the next VM gets them; nothing is configured by hand in a VM only.
- A small footprint is the point: a new process, package or default MUST earn its memory and disk. Measure before and after, and keep the README's figures true.
- What Ferrumbase itself should do belongs in Ferrumbase.
- Scripts MUST pass `shellcheck host/*.sh vm/*.sh test/*.sh` and `test/vm.sh`. A change to what Ferrumbase meets in the VM MUST also pass `test/vm.sh <release>` with the real binary, and Ferrumbase's `node compat/run.ts external` against a new VM. The suite needs `FERRUMBASE_LISTEN=0.0.0.0:8000`, `FERRUMBASE_PUBLIC_URL=http://<vm-ip>:8000`, and the URLs, limits, S3 keys and schemas of `compat/lib/stack.ts` and `compat/run.ts` in that VM's `/etc/ferrumbase/env`; its tests of watching tables fail unless `wal_level` is `logical`.
- Code MUST explain itself; comments SHOULD NOT be needed. Comments and docs MAY record a reason the code cannot show and MUST NOT explain how it works.
- All prose — comments, docs, messages — MUST stay terse; prescriptions use RFC 2119.
