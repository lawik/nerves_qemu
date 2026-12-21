# SPDX-FileCopyrightText: 2025 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule Mix.Tasks.Nerves.Qemu do
  @shortdoc "Run the firmware in QEMU"

  @moduledoc """
  Boots the project's firmware in QEMU, with its console in this terminal.

      MIX_TARGET=qemu_aarch64 mix firmware
      MIX_TARGET=qemu_aarch64 mix nerves.qemu

  QEMU owns the terminal while it runs. `Ctrl-A X` stops it, and `Ctrl-A C`
  switches to the QEMU monitor and back.

  Stopping QEMU is pulling the plug: what the device wrote in its last few
  seconds may not have reached the disk. Run `poweroff` at the IEx prompt to
  shut it down properly instead.

  ## Devices

  What boots is a device: a disk image that the firmware was written to, the
  way `mix burn` writes it to an SD card. Running the task again starts the
  same device again, with everything it stored still there.

  When the firmware has been rebuilt since, the device is upgraded to it
  first. That is the firmware's `upgrade` task, as `mix upload` would run it,
  so the new firmware goes to the other slot and the device keeps its data.
  `--fresh` writes the disk from scratch instead.

  Without a name this is always the one device called `default`. A name makes
  another one with a disk of its own, and running with that name again starts
  it again:

      mix nerves.qemu --name second

  Devices with different names can run at the same time. Each has its own
  hardware address, and so its own serial number and hostname, and its own
  port on this machine for SSH. `default` is on port 10022 and a named device
  takes a free port when it is made and keeps it:

      ssh -p 10022 localhost

  The task says which port it is when it starts, and `--list` shows them all.

  Devices are kept with the rest of what Nerves caches, in
  `~/.nerves/qemu/<app>-<target>/<name>` (or under `$XDG_DATA_HOME/nerves`), so
  they outlive a clean build. Delete the directory to get rid of one.

  A firmware file can be given instead of using the project's:

      mix nerves.qemu path/to/other.fw

  ## Options

    * `--name NAME` - the device to start. Defaults to `default`.
    * `--fresh` - write the disk image again, discarding what the device
      stored on it
    * `--list` - list this project's devices and stop
    * `--print` - print the QEMU command instead of running it
    * `--prepare` - write the disk image and stop
    * `--image-dir DIR` - keep the device in `DIR` rather than with the others
    * `--memory MB` - RAM for the guest
    * `--smp N` - number of CPUs
    * `--ssh-port PORT` - the port on this machine that reaches the guest's
      SSH, from now on
    * `--forward HOST:GUEST` - forward another TCP port. May be repeated.
    * `--no-network` - give the guest no network device
    * `--display` - open a window with the guest's display, for firmware that
      draws to the screen
    * `--accel kvm|hvf|tcg` - how to run the guest's CPU, rather than the
      fastest that the host has

  Anything after `--` is passed on to QEMU:

      mix nerves.qemu -- -device virtio-rng-device

  How the guest has to look for the Nerves system to boot comes from the
  system itself. See `NervesQEMU.Machine`.
  """

  use Mix.Task

  alias NervesQEMU.Command
  alias NervesQEMU.Host
  alias NervesQEMU.Image
  alias NervesQEMU.Project

  @switches [
    name: :string,
    list: :boolean,
    fresh: :boolean,
    print: :boolean,
    prepare: :boolean,
    image_dir: :string,
    memory: :integer,
    smp: :integer,
    ssh_port: :integer,
    forward: :keep,
    network: :boolean,
    display: :boolean,
    accel: :string
  ]

  @default_name "default"
  @default_ssh_port 10022
  @default_mac "fe:db:ed:de:d0:01"

  @impl Mix.Task
  def run(argv) do
    {argv, qemu_args} = split_passthrough(argv)
    {opts, positional} = OptionParser.parse!(argv, strict: @switches)

    if Keyword.get(opts, :list, false) do
      list()
    else
      start(opts, positional, qemu_args)
    end
  end

  defp start(opts, positional, qemu_args) do
    firmware = firmware(positional)
    name = name(opts)
    dir = Path.expand(opts[:image_dir] || Path.join(Project.devices_dir(), name))
    image = image(dir, name, firmware, opts)

    if not Keyword.get(opts, :prepare, false) do
      qemu = qemu(image.machine.arch)
      command_opts = command_opts(image, name, opts, qemu_args)
      args = Command.args(image.machine, command_opts)

      if Keyword.get(opts, :print, false) do
        Mix.shell().info(Command.to_shell(qemu, args))
      else
        boot(qemu, args, name, command_opts)
      end
    end
  end

  defp firmware(positional) do
    firmware =
      case positional do
        [] -> Project.firmware_path()
        [firmware] -> Path.expand(firmware)
        _ -> Mix.raise("Expected at most one firmware file, got: #{Enum.join(positional, " ")}")
      end

    if not File.exists?(firmware) do
      Mix.raise("""
      No firmware at #{firmware}

      Build it first:

          mix firmware
      """)
    end

    firmware
  end

  defp qemu(arch) do
    case Host.qemu(arch) do
      {:ok, qemu} -> qemu
      {:error, message} -> Mix.raise(message)
    end
  end

  defp name(opts) do
    name = Keyword.get(opts, :name, @default_name)

    if name =~ ~r/^[A-Za-z0-9][A-Za-z0-9_.-]*$/ do
      name
    else
      Mix.raise("A device name is letters, digits, '.', '_' and '-', got: #{name}")
    end
  end

  defp list() do
    dir = Project.devices_dir()

    case dir |> Path.join("*/disk.img") |> Path.wildcard() |> Enum.sort() do
      [] ->
        Mix.shell().info("No devices in #{dir}")

      disks ->
        Mix.shell().info("Devices in #{dir}:\n")

        for disk <- disks do
          device = Path.dirname(disk)
          name = Path.basename(device)
          port = read_ssh_port(device) || "-"
          Mix.shell().info("  #{String.pad_trailing(name, 20)} ssh -p #{port} localhost")
        end
    end
  end

  defp split_passthrough(argv) do
    case Enum.split_while(argv, &(&1 != "--")) do
      {argv, ["--" | qemu_args]} -> {argv, qemu_args}
      {argv, []} -> {argv, []}
    end
  end

  defp image(dir, name, firmware, opts) do
    cond do
      Keyword.get(opts, :fresh, false) or not File.exists?(Path.join(dir, "disk.img")) ->
        Mix.shell().info(
          "Writing #{Path.relative_to_cwd(firmware)} to a new disk for device '#{name}'"
        )

        Image.create!(dir, image_opts(firmware))

      Image.stale?(dir, firmware) ->
        Mix.shell().info("Upgrading device '#{name}' to #{Path.relative_to_cwd(firmware)}")
        upgrade(dir, name, firmware)

      true ->
        # The image remembers its machine for a host that cannot ask the
        # system. Here the system can be asked, and it may have changed.
        %{Image.load!(dir) | machine: Project.machine!(), images: Project.system_images!()}
    end
  end

  defp image_opts(firmware) do
    [firmware: firmware, machine: Project.machine!(), images: Project.system_images!()]
  end

  defp upgrade(dir, name, firmware) do
    Image.upgrade!(dir, image_opts(firmware))
  rescue
    e in RuntimeError ->
      Mix.raise("""
      Device '#{name}' could not be upgraded to the new firmware:

      #{Exception.message(e)}
      Start it from a new disk instead, which discards what it stored:

          mix nerves.qemu --fresh#{if name == @default_name, do: "", else: " --name " <> name}
      """)
  end

  # A device keeps the port it was first given, so that what is set up
  # against it, such as an ssh configuration, keeps working.
  defp ssh_port(dir, name, opts) do
    port =
      cond do
        port = opts[:ssh_port] -> port
        port = read_ssh_port(dir) -> port
        name == @default_name -> @default_ssh_port
        true -> free_port()
      end

    if File.dir?(dir), do: File.write!(Path.join(dir, "ssh_port"), "#{port}\n")
    port
  end

  defp read_ssh_port(dir) do
    with {:ok, contents} <- File.read(Path.join(dir, "ssh_port")),
         {port, _} <- Integer.parse(contents) do
      port
    else
      _ -> nil
    end
  end

  defp free_port() do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end

  # Nerves systems take the serial number, and from it the hostname, from the
  # hardware address, so devices that run side by side need their own.
  defp mac(@default_name), do: @default_mac

  defp mac(name) do
    <<a, b, c, _::binary>> = :crypto.hash(:sha256, name)

    [0xFE, 0xDB, 0xED, a, b, c]
    |> Enum.map_join(":", &(&1 |> Integer.to_string(16) |> String.pad_leading(2, "0")))
    |> String.downcase()
  end

  defp command_opts(image, name, opts, qemu_args) do
    forwards =
      [{ssh_port(image.dir, name, opts), 22}] ++
        (opts |> Keyword.get_values(:forward) |> Enum.map(&parse_forward/1))

    [
      disk: image.disk,
      images: image.images,
      network: Keyword.get(opts, :network, true),
      forward: forwards,
      mac: mac(name),
      display: Keyword.get(opts, :display, false),
      console: :stdio,
      args: qemu_args
    ]
    |> put_present(:memory, opts[:memory])
    |> put_present(:smp, opts[:smp])
    |> put_present(:accel, parse_accel(opts[:accel]))
  end

  defp put_present(keyword, _key, nil), do: keyword
  defp put_present(keyword, key, value), do: Keyword.put(keyword, key, value)

  defp parse_forward(forward) do
    with [host, guest] <- String.split(forward, ":"),
         {host, ""} <- Integer.parse(host),
         {guest, ""} <- Integer.parse(guest) do
      {host, guest}
    else
      _ -> Mix.raise("Expected --forward HOST_PORT:GUEST_PORT, got: #{forward}")
    end
  end

  defp parse_accel(nil), do: nil
  defp parse_accel(accel) when accel in ["kvm", "hvf", "tcg"], do: String.to_atom(accel)
  defp parse_accel(other), do: Mix.raise("Expected --accel kvm, hvf or tcg, got: #{other}")

  defp boot(qemu, args, name, command_opts) do
    case terminal() do
      :ok ->
        :ok

      {:error, reason} ->
        Mix.raise("""
        QEMU needs a terminal for the guest's console, and this is not one:
        #{reason}

        Run this from a terminal, or get the command to run elsewhere with:

            mix nerves.qemu --print
        """)
    end

    forwards = if command_opts[:network], do: command_opts[:forward], else: []

    case Enum.reject(forwards, fn {host, _guest} -> port_free?(host) end) do
      [] ->
        :ok

      [{host, 22} | _] ->
        Mix.raise("""
        Port #{host} on this machine is in use, so it cannot be forwarded to
        the guest's SSH. Is device '#{name}' already running?

        To run another device beside it, give it a name:

            mix nerves.qemu --name another
        """)

      [{host, guest} | _] ->
        Mix.raise("""
        Port #{host} on this machine is in use, so it cannot be forwarded to
        port #{guest} of the guest. Pick another with --forward.
        """)
    end

    Mix.shell().info(banner(name, forwards))

    case InteractiveCmd.cmd(qemu, args) do
      {_, 0} -> :ok
      {_, status} -> Mix.raise("QEMU exited with status #{status}")
    end
  end

  defp terminal() do
    with :ok <- InteractiveCmd.check_requirements() do
      # A redirected stdin or stdout passes the check above, and QEMU would
      # then run with a console nobody can type at or leave.
      opts = with {:error, _} <- :io.getopts(), do: []

      if Keyword.get(opts, :stdin, true) and Keyword.get(opts, :stdout, true) do
        :ok
      else
        {:error, "Standard input or output is redirected"}
      end
    end
  end

  defp banner(name, forwards) do
    ssh =
      case List.keyfind(forwards, 22, 1) do
        {host, 22} -> "\nSSH to it with: ssh -p #{host} localhost"
        nil -> ""
      end

    """
    Booting device '#{name}' in QEMU. Ctrl-A X stops it, Ctrl-A C opens the QEMU monitor.#{ssh}
    """
  end

  defp port_free?(port) do
    case :gen_tcp.listen(port, ip: {127, 0, 0, 1}, reuseaddr: true) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      {:error, _} ->
        false
    end
  end
end
