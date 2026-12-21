# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesQEMU.Project do
  @moduledoc false

  # What the current Mix project knows about its firmware and Nerves system.
  # Only meaningful with MIX_TARGET set to a target that has a system.

  alias NervesQEMU.Machine

  @spec firmware_path() :: Path.t()
  def firmware_path() do
    config = Mix.Project.config()
    images = config[:images_path] || Path.join([Mix.Project.build_path(), "nerves", "images"])
    Path.expand(Path.join(images, "#{config[:app]}.fw"))
  end

  @doc """
  Where the devices of this project live.

  They are kept with the rest of what Nerves caches rather than under
  `_build`, so that a device outlives a clean build, as a real one does.
  """
  @spec devices_dir() :: Path.t()
  def devices_dir() do
    data =
      case System.get_env("XDG_DATA_HOME") do
        nil -> Path.join(System.user_home!(), ".nerves")
        dir -> Path.join(dir, "nerves")
      end

    Path.join([data, "qemu", "#{Mix.Project.config()[:app]}-#{Mix.target()}"])
  end

  @doc """
  The system's `images` directory, where its bootloader is.

  The Nerves tooling exports it while it loads the project's dependencies,
  which has happened by the time a task from a dependency runs.
  """
  @spec system_images!() :: Path.t()
  def system_images!() do
    cond do
      images = System.get_env("NERVES_SDK_IMAGES") ->
        images

      system = System.get_env("NERVES_SYSTEM") ->
        Path.join(system, "images")

      true ->
        Mix.raise("""
        The Nerves system for this project has not been loaded, so there is
        nothing to boot. Set MIX_TARGET to a target that runs under QEMU:

            MIX_TARGET=qemu_aarch64 mix nerves.qemu
        """)
    end
  end

  @doc """
  The machine that the project's Nerves system declares.
  """
  @spec machine!() :: Machine.t()
  def machine!() do
    case systems() do
      [{app, nerves}] ->
        case nerves[:qemu] do
          nil ->
            Mix.raise("""
            The Nerves system #{inspect(app)} does not say how to run it under QEMU.

            A system that supports QEMU has a :qemu entry in its :nerves_package
            configuration. See NervesQEMU.Machine.
            """)

          spec ->
            Machine.new!(spec)
        end

      [] ->
        Mix.raise("""
        No Nerves system among the dependencies of this project. Set
        MIX_TARGET to a target that runs under QEMU:

            MIX_TARGET=qemu_aarch64 mix nerves.qemu
        """)

      systems ->
        Mix.raise("More than one Nerves system: #{inspect(Keyword.keys(systems))}")
    end
  end

  # The dependencies whose mix.exs declares a Nerves system, with their Nerves
  # configuration. This reads mix.exs rather than asking Nerves so that it
  # does not depend on which Nerves version is in use.
  defp systems() do
    here = {Mix.Project.config()[:app], File.cwd!()}

    for {app, path} <- [here | Enum.to_list(Mix.Project.deps_paths())],
        mentions_system?(path),
        nerves = nerves_config(app, path),
        nerves[:type] == :system,
        uniq: true do
      {app, nerves}
    end
  end

  # Evaluating a mix.exs is not free and most dependencies are not systems.
  defp mentions_system?(path) do
    case File.read(Path.join(path, "mix.exs")) do
      {:ok, contents} -> contents =~ ~r/type:\s*:system/
      {:error, _} -> false
    end
  end

  defp nerves_config(app, path) do
    config =
      if app == Mix.Project.config()[:app] do
        Mix.Project.config()
      else
        Mix.Project.in_project(app, path, fn _module -> Mix.Project.config() end)
      end

    config[:nerves_package] || config[:nerves]
  end
end
