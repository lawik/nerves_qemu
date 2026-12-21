# QemuExample

A Nerves project for the `qemu_aarch64` target, set up to be run and tested
with NervesQEMU.

## Running it

```sh
export MIX_TARGET=qemu_aarch64
mix deps.get
mix firmware
mix nerves.qemu
```

## Testing it

```sh
mix test
```

The tests run on the host and boot the firmware in QEMU. `test/test_helper.exs`
builds two firmwares and an image of each, and every test starts guests of its
own from those:

| Test | Firmware | How it talks to the guest |
| --- | --- | --- |
| `test/console_test.exs` | `MIX_ENV=dev` | the IEx prompt on the console, and SSH's port |
| `test/peer_test.exs` | `MIX_ENV=peer` | `:peer` calls into the device's BEAM |

## `MIX_ENV=peer`

A guest that is driven as a `:peer` node has no IEx prompt, because its
console carries `peer_bridge`'s protocol instead. That makes it a firmware of
its own, and the environment is what selects it, in three places that only
work together:

| Where | What it does |
| --- | --- |
| `config/target.exs` | has `erlinit` start the BEAM through `peer_bridge` |
| `rel/vm.args.eex` | gives the BEAM `-user peer` in place of the Elixir shell |
| `mix.exs` | adds the release step that installs the `peer_bridge` binary |

Being an environment also gives it a build directory of its own, so building
one firmware does not disturb the other.
