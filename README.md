# NervesQEMU

Run Nerves firmware in QEMU, from Mix and from ExUnit.

```sh
export MIX_TARGET=qemu_aarch64
mix firmware
mix nerves.qemu
```

That boots the firmware with its console in the terminal. There is no QEMU
command line to assemble: the Nerves system says what machine it needs, and
this library works out the rest for the host it runs on.

Needed on the host: `qemu-system-<arch>` for the guest's architecture and
[`fwup`](https://github.com/fwup-home/fwup). `qemu-img` is used when present.

## Installation

A Nerves system that supports QEMU depends on this library, so a project that
uses such a system already has `mix nerves.qemu`.

Name it in the project as well to boot guests from tests, which run on the
host where the system is not a dependency:

```elixir
def deps do
  [
    {:nerves_qemu, "~> 0.1", only: [:dev, :test], runtime: false}
  ]
end
```

## `mix nerves.qemu`

QEMU owns the terminal while it runs. `Ctrl-A X` stops it, and `Ctrl-A C`
switches to the QEMU monitor and back. Stopping QEMU is pulling the plug, so
run `poweroff` at the IEx prompt first if the last few seconds of writes
matter.

### Devices

What boots is a device: a disk image that the firmware was written to, the way
`mix burn` writes it to an SD card.

| Command | What it starts |
| --- | --- |
| `mix nerves.qemu` | the device called `default`, again and again |
| `mix nerves.qemu --name bench` | the device called `bench`, made the first time it is named |
| `mix nerves.qemu --fresh` | the device from a newly written disk |
| `mix nerves.qemu --list` | nothing; lists the project's devices |

A device keeps what it stored between runs. When the firmware has been rebuilt
since the last run, the device is upgraded to it with the firmware's `upgrade`
task, the way `mix upload` does it: the new firmware goes to the other slot
and the data stays.

Devices with different names can run at the same time. Each has its own
hardware address, and so its own serial number and hostname, and its own port
on the host for SSH. `default` is on 10022. A named device takes a free port
when it is made and keeps it. The task prints the port as it starts:

```sh
ssh -p 10022 localhost
```

Devices live with the rest of what Nerves caches, in
`~/.nerves/qemu/<app>-<target>/<name>`, so they outlive a clean build. Delete
the directory to get rid of one.

### Options

`mix help nerves.qemu` has the full list. The ones used most:

| Option | Effect |
| --- | --- |
| `--memory MB`, `--smp N` | size of the guest |
| `--ssh-port PORT` | the host port for the guest's SSH |
| `--forward HOST:GUEST` | forward another TCP port |
| `--display` | open a window with the guest's display |
| `--print` | print the QEMU command instead of running it |
| `-- ARGS` | pass the rest on to QEMU |

`mix nerves.gen.qemu` is `mix nerves.qemu --print`.

The guest's CPU is virtualized when the host has the guest's architecture
(HVF on macOS, KVM on Linux) and emulated otherwise.

## In tests

Tests run on the host, and the firmware is built for the target. A test helper
bridges the two by building the firmware once and writing it to an image:

```elixir
# test/test_helper.exs
:persistent_term.put(:image, NervesQEMU.Image.build!(target: :qemu_aarch64))
ExUnit.start()
```

Every guest boots from a copy-on-write overlay of that image, so guests share
nothing, start without copying anything, and can run in parallel.

### A guest with a console

`NervesQEMU.VM` is a process that owns a QEMU guest. It collects what the
console prints, takes input for it, and forwards ports:

```elixir
setup do
  %{vm: start_supervised!({NervesQEMU.VM, image: :persistent_term.get(:image), forward: [22]})}
end

test "boots to a prompt", %{vm: vm} do
  assert {:ok, _} = NervesQEMU.VM.await_console(vm, "iex(1)>", 120_000)
  port = NervesQEMU.VM.host_port(vm, 22)
  ...
end
```

### A guest as a `:peer` node

`NervesQEMU.Peer` gives a test the device's own BEAM to call into, over the
serial console with [peer_bridge](https://github.com/fhunleth/peer_bridge):

```elixir
{:ok, peer} = NervesQEMU.Peer.start_link(image: image)

assert :peer.call(peer, Nerves.Runtime, :mix_target, []) == :qemu_aarch64
```

The firmware has to start its BEAM through `peer_bridge` for this, which the
documentation of `NervesQEMU.Peer` describes and [`example`](example) shows.

### Nothing left running

A guest stops when the process that owns it does, and also when the BEAM is
killed outright. An interrupted test run leaves no QEMU behind holding disk
images and ports.

## For Nerves systems

A system describes the machine its kernel and bootloader expect under `:qemu`
in its `:nerves_package` configuration, and depends on this library so that
its users get the tasks:

```elixir
defp nerves_package do
  [
    type: :system,
    qemu: [
      arch: "aarch64",
      machine: "virt",
      cpu: "cortex-a53",
      kernel: "little_loader.elf",
      disk_device: "virtio-blk-device,bus=virtio-mmio-bus.0",
      net_device: "virtio-net-device",
      args: ["-global", "virtio-mmio.force-legacy=false"]
    ],
    ...
  ]
end

defp deps do
  [
    {:nerves_qemu, "~> 0.1", runtime: false},
    ...
  ]
end
```

`NervesQEMU.Machine` documents the keys.

## License

Apache-2.0
