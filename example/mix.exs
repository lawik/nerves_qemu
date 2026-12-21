defmodule QemuExample.MixProject do
  use Mix.Project

  @app :qemu_example
  @version "0.1.0"
  @all_targets [:qemu_aarch64]

  def project do
    [
      app: @app,
      version: @version,
      elixir: "~> 1.20",
      archives: [nerves_bootstrap: "~> 1.17"],
      listeners: listeners(Mix.target(), Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: [{@app, release()}]
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger, :runtime_tools],
      mod: {QemuExample.Application, []}
    ]
  end

  def cli do
    [preferred_targets: [run: :host, test: :host]]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # Dependencies for all targets
      {:nerves, "~> 1.13", runtime: false},
      {:shoehorn, "~> 0.9.1"},
      {:logger_backends, "~> 1.0"},
      {:ring_logger, "~> 0.11.0"},
      {:toolshed, "~> 0.5.0"},

      # Allow Nerves.Runtime on host to support development, testing and CI.
      # See config/host.exs for usage.
      {:nerves_runtime, "~> 0.13.12"},

      # Dependencies for all targets except :host
      {:nerves_pack, "~> 0.7.1", targets: @all_targets},

      # Dependencies for specific targets
      # NOTE: It's generally low risk and recommended to follow minor version
      # bumps to Nerves systems. Since these include Linux kernel and Erlang
      # version updates, please review their release notes in case
      # changes to your application are needed.
      {:nerves_system_qemu_aarch64,
       path: "../../nerves_system_qemu_aarch64", runtime: false, targets: :qemu_aarch64},

      # The system brings this in for `mix nerves.qemu`. It is named here as
      # well because the tests use it on the host, where there is no system.
      {:nerves_qemu, path: "..", runtime: false, override: true},

      # Lets the tests drive the device as a `:peer` node over its console.
      {:peer_bridge, github: "fhunleth/peer_bridge"}
    ]
  end

  def release do
    [
      overwrite: true,
      # Erlang distribution is not started automatically.
      # See https://nerves-pack.hexdocs.pm/readme.html#erlang-distribution
      cookie: "#{@app}_cookie",
      include_erts: &Nerves.Release.erts/0,
      steps: steps(Mix.env()),
      strip_beams: Mix.env() == :prod or [keep: ["Docs"]]
    ]
  end

  # `MIX_ENV=peer` builds the firmware that the tests drive as a `:peer` node.
  # Its console carries peer_bridge's protocol rather than an IEx prompt, so it
  # is a build of its own. config/target.exs and rel/vm.args.eex have the rest.
  defp steps(:peer) do
    [&Nerves.Release.init/1, &NervesQEMU.Peer.install_bridge/1, :assemble]
  end

  defp steps(_env), do: [&Nerves.Release.init/1, :assemble]

  # Uncomment the following line if using Phoenix > 1.8.
  # defp listeners(:host, :dev), do: [Phoenix.CodeReloader]
  defp listeners(_, _), do: []
end
