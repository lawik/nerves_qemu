# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesQEMU.Peer do
  @moduledoc """
  A QEMU guest as an Erlang `:peer` node.

      {:ok, peer} = NervesQEMU.Peer.start_link(image: image)

      :peer.call(peer, Nerves.Runtime.KV, :get_active, ["nerves_fw_version"])

  This is the BEAM of the device, running the firmware's own applications, so
  a test calls the code it is about rather than typing at a prompt and reading
  what comes back.

  The guest is controlled over its serial console with
  [`peer_bridge`](https://github.com/fhunleth/peer_bridge) at both ends. It
  needs no network and no Erlang distribution, and it works the same on every
  host. In return the firmware has to be built for it:

    * `:peer_bridge` is a dependency of the firmware and of the project that
      runs the tests
    * `erlinit` starts the BEAM through it, with
      `config :nerves, :erlinit, alternate_exec: "/srv/erlang/bin/peer_bridge"`
    * the release installs the binary at that path, with `install_bridge/1`
      as a release step
    * `rel/vm.args.eex` has `-user peer` in place of the options that start
      IEx

  Such a firmware has no IEx prompt on its console, so it is normally a build
  of its own, for instance under a `MIX_ENV` kept for it.

  The guest stops when the peer does, including when the process that started
  it exits or the BEAM goes away.
  """

  alias NervesQEMU.Image

  @doc """
  Starts a guest and waits for its BEAM to answer.

  ## Options

    * `:image` - a `NervesQEMU.Image`, or the directory of one. Required.
    * `:peer` - further options for `:peer.start_link/1`, as a map. The
      default waits 60 seconds for the guest to boot, which `:wait_boot`
      changes.
    * `:peer_bridge` - the `peer_bridge` binary for the host. Defaults to the
      one the `:peer_bridge` dependency built.

  The options of `NervesQEMU.Command.args/2` are passed on, apart from
  `:disk` and `:console`.
  """
  @spec start_link(keyword()) :: {:ok, pid()} | {:error, term()}
  def start_link(opts) do
    {image, opts} = Keyword.pop!(opts, :image)
    image = if is_binary(image), do: Image.load!(image), else: image
    {peer_opts, opts} = Keyword.pop(opts, :peer, %{})
    {bridge, opts} = Keyword.pop_lazy(opts, :peer_bridge, &peer_bridge!/0)

    dir = NervesQEMU.run_dir!()
    opts = Keyword.merge(opts, disk: NervesQEMU.overlay!(image, dir), console: :raw_stdio)
    {qemu, args} = NervesQEMU.command(image, opts)

    # peer_bridge starts the command itself and sends it SIGTERM when its own
    # stdin closes, which is what happens when the peer or the BEAM goes away.
    #
    # The command is a shell script, for two reasons. :peer adds the arguments
    # it would give `erl` to the end of the command, and a script handed over
    # as one string leaves those as arguments nobody reads. And the guest's
    # disk has to go once QEMU has, which nothing in a BEAM that is itself
    # going away can be relied on to do. The console is QEMU's stdin, which a
    # shell takes away from a background command unless it is passed on under
    # another number.
    script = """
    exec 3<&0
    #{Enum.map_join([qemu | args], " ", &shell_quote/1)} <&3 3<&- &
    pid=$!
    trap 'kill $pid 2>/dev/null' TERM INT HUP
    wait $pid
    wait $pid
    rm -rf #{shell_quote(dir)}
    """

    exec =
      {to_charlist(bridge),
       Enum.map(["--raw-to-link", "--", "/bin/sh", "-c", script], &to_charlist/1)}

    result =
      %{wait_boot: 60_000}
      |> Map.merge(Map.new(peer_opts))
      |> Map.merge(%{connection: :standard_io, exec: exec})
      |> :peer.start_link()

    case result do
      # The guest is reached over its console rather than over distribution,
      # so it has no node name worth returning.
      {:ok, peer, _node} ->
        {:ok, peer}

      {:ok, peer} ->
        {:ok, peer}

      {:error, _reason} = error ->
        File.rm_rf(dir)
        error
    end
  end

  @bridge_path "bin/peer_bridge"

  @doc """
  A release step that puts `peer_bridge` where `erlinit` is told to find it.

      steps: [&Nerves.Release.init/1, &NervesQEMU.Peer.install_bridge/1, :assemble]

  The binary ends up at `/srv/erlang/#{@bridge_path}` on the device, as a link
  to the one in the `:peer_bridge` application, whose path changes with its
  version.
  """
  @spec install_bridge(Mix.Release.t()) :: Mix.Release.t()
  def install_bridge(%{applications: applications, path: path} = release) do
    vsn =
      case applications[:peer_bridge] do
        nil -> raise "peer_bridge is not part of the release. Add it to the dependencies."
        app -> app[:vsn]
      end

    link = Path.join(path, @bridge_path)
    File.mkdir_p!(Path.dirname(link))
    _ = File.rm(link)
    File.ln_s!("../lib/peer_bridge-#{vsn}/priv/peer_bridge", link)

    release
  end

  defp peer_bridge!() do
    case :code.priv_dir(:peer_bridge) do
      {:error, _} ->
        raise """
        NervesQEMU.Peer needs peer_bridge on the host. Add it to the project's
        dependencies:

            {:peer_bridge, github: "fhunleth/peer_bridge"}
        """

      priv ->
        Path.join(priv, "peer_bridge")
    end
  end

  defp shell_quote(arg), do: "'" <> String.replace(arg, "'", "'\\''") <> "'"
end
