# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesQEMU.VM do
  @moduledoc """
  A QEMU guest as a process.

      image = NervesQEMU.Image.load!("tmp/nerves_qemu/qemu_aarch64_dev")
      {:ok, vm} = NervesQEMU.VM.start_link(image: image, forward: [22])

      {:ok, _} = NervesQEMU.VM.await_console(vm, "iex(1)>", 60_000)
      NervesQEMU.VM.write(vm, "Nerves.Runtime.KV.get_active(\\"nerves_fw_version\\")\\n")
      ssh_port = NervesQEMU.VM.host_port(vm, 22)

  The guest lives as long as the process does. Stopping the process stops
  QEMU, and so does the BEAM going away for any reason, so a test run that is
  interrupted leaves nothing running.

  Each guest boots from a disk of its own, made with `NervesQEMU.overlay!/2`,
  so guests started from one image do not see each other's writes and the
  image itself is never changed. The disk is removed with the guest.

  In ExUnit:

      setup do
        vm = start_supervised!({NervesQEMU.VM, image: image()})
        %{vm: vm}
      end

  When QEMU exits by itself, for instance because the guest powered off, the
  process stays so that the console can still be read. `await_exit/2` waits
  for that.
  """

  use GenServer, restart: :temporary

  alias NervesQEMU.Image

  @type option() ::
          {:image, Image.t() | Path.t()}
          | {:forward, [guest_port :: 1..65535]}
          | {:name, GenServer.name()}
          | NervesQEMU.Command.option()

  @typedoc "Something to look for in what the console has printed."
  @type pattern() :: String.t() | Regex.t()

  defstruct [
    :port,
    :os_pid,
    :socket,
    :dir,
    :forwards,
    :exit_status,
    console: [],
    log: [],
    waiters: []
  ]

  @doc """
  Starts a guest.

  ## Options

    * `:image` - a `NervesQEMU.Image`, or the directory of one. Required.
    * `:forward` - guest TCP ports to make reachable from the host. Each gets
      a free port on the host's loopback interface, which `host_port/2`
      reports. Defaults to none.
    * `:name` - a name to register the process under.

  The options of `NervesQEMU.Command.args/2` are passed on, apart from
  `:disk`, `:console` and `:forward`.
  """
  @spec start_link([option()]) :: GenServer.on_start()
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name)
    GenServer.start_link(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  @doc """
  Everything the guest has written to its console so far.
  """
  @spec console(GenServer.server()) :: binary()
  def console(vm), do: GenServer.call(vm, :console)

  @doc """
  Waits until `pattern` shows up in what the console has printed.

  Everything printed since the guest started counts, so it does not matter
  whether the text arrived before the call. Returns the console output so
  far. `{:error, :timeout}` and `{:error, {:exited, status}}` carry it too.
  """
  @spec await_console(GenServer.server(), pattern(), timeout()) ::
          {:ok, binary()} | {:error, :timeout | {:exited, non_neg_integer()}, binary()}
  def await_console(vm, pattern, timeout \\ 60_000) do
    ref = make_ref()

    case GenServer.call(vm, {:await, ref, pattern}, :infinity) do
      :wait ->
        receive do
          {^ref, result} -> result
        after
          timeout -> {:error, :timeout, GenServer.call(vm, {:cancel, ref})}
        end

      result ->
        result
    end
  end

  @doc """
  Writes to the guest's console, as if typed.
  """
  @spec write(GenServer.server(), iodata()) :: :ok | {:error, term()}
  def write(vm, data), do: GenServer.call(vm, {:write, data})

  @doc """
  The port on the host that is forwarded to `guest_port`.
  """
  @spec host_port(GenServer.server(), 1..65535) :: 1..65535
  def host_port(vm, guest_port), do: GenServer.call(vm, {:host_port, guest_port})

  @doc """
  Waits for QEMU to exit on its own and returns its exit status.
  """
  @spec await_exit(GenServer.server(), timeout()) :: {:ok, non_neg_integer()} | {:error, :timeout}
  def await_exit(vm, timeout \\ 60_000) do
    ref = make_ref()

    case GenServer.call(vm, {:await, ref, :exit}, :infinity) do
      :wait ->
        receive do
          {^ref, result} -> result
        after
          timeout ->
            GenServer.call(vm, {:cancel, ref})
            {:error, :timeout}
        end

      result ->
        result
    end
  end

  @doc """
  Stops the guest and removes its disk.
  """
  @spec stop(GenServer.server()) :: :ok
  def stop(vm), do: GenServer.stop(vm)

  @impl GenServer
  def init(opts) do
    # Without this a linked test process that exits would take this one with
    # it before terminate/2 could stop QEMU.
    Process.flag(:trap_exit, true)

    {image, opts} = Keyword.pop!(opts, :image)
    image = if is_binary(image), do: Image.load!(image), else: image
    {guest_ports, opts} = Keyword.pop(opts, :forward, [])

    dir = NervesQEMU.run_dir!()
    socket_path = Path.join(dir, "console")
    forwards = Map.new(guest_ports, fn guest -> {guest, free_port()} end)

    opts =
      Keyword.merge(opts,
        disk: NervesQEMU.overlay!(image, dir),
        console: {:unix, socket_path},
        forward: Enum.map(forwards, fn {guest, host} -> {host, guest} end)
      )

    {qemu, args} = NervesQEMU.command(image, opts)
    supervise = Path.join(:code.priv_dir(:nerves_qemu), "supervise.sh")

    port =
      Port.open({:spawn_executable, System.find_executable("sh")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        env: [{~c"NERVES_QEMU_RUN_DIR", to_charlist(dir)}],
        args: [supervise, qemu | args]
      ])

    {:os_pid, os_pid} = Port.info(port, :os_pid)
    state = %__MODULE__{port: port, os_pid: os_pid, dir: dir, forwards: forwards}

    case connect(socket_path, port, [], System.monotonic_time(:millisecond) + 10_000) do
      {:ok, socket, log} ->
        {:ok, %{state | socket: socket, log: log}}

      {:error, reason} ->
        shut_down(state)
        {:stop, reason}
    end
  end

  # QEMU creates the socket as it starts, so it is not there straight away.
  defp connect(path, port, log, deadline) do
    receive do
      {^port, {:data, data}} ->
        connect(path, port, [log, data], deadline)

      {^port, {:exit_status, status}} ->
        {:error, {:qemu_exited, status, IO.iodata_to_binary(log)}}
    after
      20 ->
        case :gen_tcp.connect({:local, path}, 0, [:binary, active: true]) do
          {:ok, socket} ->
            {:ok, socket, log}

          {:error, reason} ->
            if System.monotonic_time(:millisecond) > deadline do
              {:error, {:console, reason, IO.iodata_to_binary(log)}}
            else
              connect(path, port, log, deadline)
            end
        end
    end
  end

  defp free_port() do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end

  @impl GenServer
  def handle_call(:console, _from, state) do
    {:reply, output(state), state}
  end

  def handle_call({:await, ref, what}, {pid, _tag}, state) do
    case check(what, state) do
      nil -> {:reply, :wait, %{state | waiters: [{ref, pid, what} | state.waiters]}}
      result -> {:reply, result, state}
    end
  end

  def handle_call({:cancel, ref}, _from, state) do
    {:reply, output(state), %{state | waiters: List.keydelete(state.waiters, ref, 0)}}
  end

  def handle_call({:write, _data}, _from, %{socket: nil} = state) do
    {:reply, {:error, :closed}, state}
  end

  def handle_call({:write, data}, _from, state) do
    {:reply, :gen_tcp.send(state.socket, data), state}
  end

  def handle_call({:host_port, guest_port}, _from, state) do
    {:reply, Map.fetch!(state.forwards, guest_port), state}
  end

  @impl GenServer
  def handle_info({:tcp, socket, data}, %{socket: socket} = state) do
    {:noreply, notify(%{state | console: [state.console, data]})}
  end

  def handle_info({:tcp_closed, socket}, %{socket: socket} = state) do
    {:noreply, %{state | socket: nil}}
  end

  def handle_info({:tcp_error, socket, _reason}, %{socket: socket} = state) do
    {:noreply, %{state | socket: nil}}
  end

  # What QEMU itself has to say, as opposed to the guest.
  def handle_info({port, {:data, data}}, %{port: port} = state) do
    {:noreply, %{state | log: [state.log, data]}}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    {:noreply, notify(%{state | port: nil, exit_status: status})}
  end

  def handle_info(_other, state) do
    {:noreply, state}
  end

  @impl GenServer
  def terminate(_reason, state) do
    shut_down(state)
  end

  defp output(state), do: IO.iodata_to_binary(state.console)

  defp notify(state) do
    # Flattened once here so that a long boot does not rebuild the binary for
    # every waiter.
    state = %{state | console: [output(state)]}

    waiters =
      Enum.reject(state.waiters, fn {ref, pid, what} ->
        if result = check(what, state) do
          send(pid, {ref, result})
        end
      end)

    %{state | waiters: waiters}
  end

  defp check(:exit, %{exit_status: nil}), do: nil
  defp check(:exit, %{exit_status: status}), do: {:ok, status}

  defp check(pattern, state) do
    output = output(state)

    cond do
      output =~ pattern -> {:ok, output}
      state.exit_status -> {:error, {:exited, state.exit_status}, output}
      true -> nil
    end
  end

  defp shut_down(state) do
    if state.socket, do: :gen_tcp.close(state.socket)

    if state.port do
      # Closing the port closes the stdin of supervise.sh, which stops QEMU.
      # It is gone when the script is, and only then is the disk free.
      Port.close(state.port)
      await_os_exit(state.os_pid, 50)
    end

    File.rm_rf(state.dir)
    :ok
  end

  defp await_os_exit(_os_pid, 0), do: :ok

  defp await_os_exit(os_pid, attempts) do
    case System.cmd("kill", ["-0", to_string(os_pid)], stderr_to_stdout: true) do
      {_, 0} ->
        Process.sleep(100)
        await_os_exit(os_pid, attempts - 1)

      _ ->
        :ok
    end
  end
end
