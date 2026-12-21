# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesQEMU.Command do
  @moduledoc """
  Turns a `NervesQEMU.Machine` into a QEMU command line.
  """

  alias NervesQEMU.Host
  alias NervesQEMU.Machine

  @default_mac "fe:db:ed:de:d0:01"

  @typedoc """
  Where the guest's serial console goes.

    * `:stdio` - the terminal QEMU was started from, shared with the QEMU
      monitor. This is `-nographic`, and what a person wants.
    * `:raw_stdio` - QEMU's stdin and stdout and nothing else, for a program
      that speaks a protocol over the console.
    * `{:unix, path}` - a unix socket that QEMU listens on.
  """
  @type console() :: :stdio | :raw_stdio | {:unix, Path.t()}

  @type option() ::
          {:disk, Path.t()}
          | {:disk_format, String.t()}
          | {:images, Path.t()}
          | {:accel, Host.accel()}
          | {:memory, pos_integer()}
          | {:smp, pos_integer()}
          | {:network, boolean()}
          | {:forward, [{host_port :: 1..65535, guest_port :: 1..65535}]}
          | {:mac, String.t()}
          | {:console, console()}
          | {:display, boolean()}
          | {:args, [String.t()]}

  @doc """
  The arguments for running `machine`, without the QEMU binary itself.

  ## Options

    * `:disk` - the disk image holding the firmware. Required.
    * `:disk_format` - `"raw"` or `"qcow2"`. Defaults to what the extension of
      `:disk` says.
    * `:images` - the Nerves system's `images` directory. Required when the
      machine names a `:kernel`.
    * `:accel` - `:kvm`, `:hvf` or `:tcg`. Defaults to
      `NervesQEMU.Host.accel/1`.
    * `:memory` - MiB of RAM, overriding the machine's.
    * `:smp` - number of CPUs, overriding the machine's.
    * `:network` - whether to attach the machine's network device to QEMU's
      user mode network. Defaults to `true`.
    * `:forward` - `{host_port, guest_port}` pairs. Each forwards a TCP port
      on the host's loopback interface to the guest. Defaults to none.
    * `:mac` - the hardware address of the network device.
    * `:console` - see `t:console/0`. Defaults to `:stdio`.
    * `:display` - open a graphical window with the machine's display
      devices. Defaults to `false`.
    * `:args` - further arguments, added last.
  """
  @spec args(Machine.t(), [option()]) :: [String.t()]
  def args(%Machine{} = machine, opts) do
    accel = Keyword.get_lazy(opts, :accel, fn -> Host.accel(machine.arch) end)
    display? = Keyword.get(opts, :display, false)

    List.flatten([
      ["-machine", machine_arg(machine, accel)],
      ["-cpu", if(accel == :tcg, do: machine.cpu, else: "host")],
      ["-smp", to_string(opts[:smp] || machine.smp)],
      ["-m", "#{opts[:memory] || machine.memory}M"],
      kernel(machine, opts),
      machine.args,
      disk(machine, opts),
      network(machine, opts),
      if(display?, do: Enum.map(machine.display_devices, &["-device", &1]), else: []),
      console(Keyword.get(opts, :console, :stdio), display?),
      Keyword.get(opts, :args, [])
    ])
  end

  defp machine_arg(machine, :tcg), do: machine.machine
  defp machine_arg(machine, accel), do: "#{machine.machine},accel=#{accel}"

  defp kernel(%Machine{kernel: nil}, _opts), do: []

  defp kernel(%Machine{kernel: kernel}, opts) do
    ["-kernel", Path.join(Keyword.fetch!(opts, :images), kernel)]
  end

  defp disk(machine, opts) do
    disk = Keyword.fetch!(opts, :disk)
    format = Keyword.get_lazy(opts, :disk_format, fn -> disk_format(disk) end)

    [
      ["-drive", "if=none,file=#{escape(disk)},format=#{format},id=vdisk"],
      ["-device", "#{machine.disk_device},drive=vdisk"]
    ]
  end

  defp disk_format(path) do
    if Path.extname(path) == ".qcow2", do: "qcow2", else: "raw"
  end

  defp network(%Machine{net_device: nil}, _opts), do: []

  defp network(%Machine{net_device: device}, opts) do
    if Keyword.get(opts, :network, true) do
      forwards =
        for {host, guest} <- Keyword.get(opts, :forward, []) do
          ",hostfwd=tcp:127.0.0.1:#{host}-:#{guest}"
        end

      mac = Keyword.get(opts, :mac, @default_mac)

      [
        ["-netdev", "user,id=eth0#{forwards}"],
        ["-device", "#{device},netdev=eth0,mac=#{mac}"]
      ]
    else
      ["-nic", "none"]
    end
  end

  # -nographic is -display none with the serial port and the monitor sharing
  # stdio. With a window the same sharing has to be asked for by name.
  defp console(:stdio, false), do: ["-nographic"]
  defp console(:stdio, true), do: ["-serial", "mon:stdio"]

  defp console(other, display?) do
    serial =
      case other do
        :raw_stdio -> "stdio"
        {:unix, path} -> "unix:#{escape(path)},server=on,wait=off"
      end

    if(display?, do: [], else: ["-display", "none"]) ++ ["-serial", serial, "-monitor", "none"]
  end

  # QEMU splits option values on commas and takes a doubled comma for a
  # literal one.
  defp escape(path), do: String.replace(path, ",", ",,")

  @doc """
  Formats a command for pasting into a shell, one option per line.
  """
  @spec to_shell(Path.t(), [String.t()]) :: String.t()
  def to_shell(qemu, args) do
    args
    |> Enum.chunk_while(
      [],
      fn
        "-" <> _ = option, [] -> {:cont, [option]}
        "-" <> _ = option, acc -> {:cont, Enum.reverse(acc), [option]}
        value, acc -> {:cont, [value | acc]}
      end,
      fn acc -> {:cont, Enum.reverse(acc), []} end
    )
    |> Enum.map(fn group -> "  " <> Enum.map_join(group, " ", &quote_arg/1) end)
    |> then(&[quote_arg(qemu) | &1])
    |> Enum.join(" \\\n")
  end

  defp quote_arg(arg) do
    if arg =~ ~r{^[\w@%+=:,./-]+$} do
      arg
    else
      "'" <> String.replace(arg, "'", "'\\''") <> "'"
    end
  end
end
