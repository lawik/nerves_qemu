# SPDX-FileCopyrightText: 2025 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule Mix.Tasks.Nerves.Gen.Qemu do
  @shortdoc "Print the QEMU command for the firmware"

  @moduledoc """
  Prints the QEMU command that `mix nerves.qemu` would run.

      MIX_TARGET=qemu_aarch64 mix nerves.gen.qemu

  This is `mix nerves.qemu --print` and takes the same options. The disk
  image the command refers to is written first, so the command can be run as
  it is printed.
  """

  use Mix.Task

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("nerves.qemu", ["--print" | argv])
  end
end
