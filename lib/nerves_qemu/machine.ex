# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesQEMU.Machine do
  @moduledoc """
  What a Nerves system needs from QEMU.

  A Nerves system that runs under QEMU describes its machine under the `:qemu`
  key of `:nerves_package` in its `mix.exs`:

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

  The system says what the guest has to look like for its kernel and
  bootloader to work. Everything about the host, such as acceleration, where
  the disk image lives and which ports are forwarded, is decided by this
  library when the machine is run.

  ## Keys

    * `:arch` - the guest architecture, as in `qemu-system-<arch>`. Required.
    * `:machine` - the QEMU machine type. Defaults to `"virt"`.
    * `:cpu` - the CPU model to emulate. When the host can virtualize the
      guest the host's CPU is used instead. Defaults to `"max"`.
    * `:memory` - RAM in MiB. Defaults to 256.
    * `:smp` - number of CPUs. Defaults to 1.
    * `:kernel` - what to pass as `-kernel`, relative to the system's `images`
      directory. Usually the bootloader. Optional.
    * `:disk_device` - the device that the firmware's disk image is attached
      to. `drive=` is added to it. Required.
    * `:net_device` - the network device. `netdev=` and `mac=` are added to
      it. Optional; without it the guest has no network.
    * `:display_devices` - devices to add when a graphical window is asked
      for, such as a GPU and a keyboard. Defaults to none.
    * `:args` - any further arguments the guest always needs.
  """

  @enforce_keys [:arch, :disk_device]
  defstruct arch: nil,
            machine: "virt",
            cpu: "max",
            memory: 256,
            smp: 1,
            kernel: nil,
            disk_device: nil,
            net_device: nil,
            display_devices: [],
            args: []

  @type t() :: %__MODULE__{
          arch: String.t(),
          machine: String.t(),
          cpu: String.t(),
          memory: pos_integer(),
          smp: pos_integer(),
          kernel: String.t() | nil,
          disk_device: String.t(),
          net_device: String.t() | nil,
          display_devices: [String.t()],
          args: [String.t()]
        }

  @doc """
  Builds a machine from the keyword list a system declares.

  Raises `ArgumentError` on a missing or unknown key, so that a typo in a
  system's `mix.exs` is reported rather than silently ignored.
  """
  @spec new!(keyword() | t()) :: t()
  def new!(%__MODULE__{} = machine), do: machine

  def new!(spec) when is_list(spec) do
    machine = struct!(__MODULE__, spec)
    %{machine | arch: to_string(machine.arch)}
  rescue
    e in [KeyError, ArgumentError] ->
      reraise ArgumentError,
              [message: "invalid QEMU machine description: " <> Exception.message(e)],
              __STACKTRACE__
  end
end
