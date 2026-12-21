# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesQEMU do
  @moduledoc """
  Run Nerves firmware in QEMU.

  There are three ways in, for three situations:

    * `mix nerves.qemu` boots the project's firmware with its console in the
      terminal. This is the one for trying things out.
    * `NervesQEMU.VM` runs a guest as a process, for tests that watch the
      console or reach the guest over the network.
    * `NervesQEMU.Peer` runs a guest as an Erlang `:peer` node, for tests that
      call functions on the device.

  All three boot a `NervesQEMU.Image`, and the Nerves system says what machine
  it needs with a `NervesQEMU.Machine`.
  """

  alias NervesQEMU.Command
  alias NervesQEMU.Host
  alias NervesQEMU.Image

  @doc """
  The QEMU binary and arguments that boot `image`.

  Takes the options of `NervesQEMU.Command.args/2`. `:disk` defaults to the
  image's own disk, which the guest then writes to.
  """
  @spec command(Image.t(), [Command.option()]) :: {Path.t(), [String.t()]}
  def command(%Image{} = image, opts \\ []) do
    qemu =
      case Host.qemu(image.machine.arch) do
        {:ok, qemu} -> qemu
        {:error, message} -> raise message
      end

    opts =
      opts
      |> Keyword.put_new(:disk, image.disk)
      |> Keyword.put_new(:images, image.images)

    {qemu, Command.args(image.machine, opts)}
  end

  @doc """
  Makes a disk for one guest out of an image, in `dir`, and returns its path.

  The disk is a copy-on-write overlay, so it takes no time and next to no
  space, and what the guest writes stays out of the image. Any number of
  guests can run from one image this way.

  Without `qemu-img` this falls back to copying the image.
  """
  @spec overlay!(Image.t(), Path.t()) :: Path.t()
  def overlay!(%Image{disk: base}, dir) do
    case System.find_executable("qemu-img") do
      nil ->
        path = Path.join(dir, "disk.img")
        File.cp!(base, path)
        path

      qemu_img ->
        path = Path.join(dir, "disk.qcow2")
        args = ["create", "-q", "-f", "qcow2", "-F", "raw", "-b", base, path]

        case System.cmd(qemu_img, args, stderr_to_stdout: true) do
          {_, 0} -> path
          {output, status} -> raise "qemu-img failed with status #{status}:\n#{output}"
        end
    end
  end

  @doc false
  # A short directory of the guest's own. Unix socket paths are limited to
  # about a hundred bytes, which rules out most build and test directories.
  @spec run_dir!() :: Path.t()
  def run_dir!() do
    name = "nqemu-" <> Base.url_encode64(:crypto.strong_rand_bytes(6), padding: false)
    dir = Path.join(System.tmp_dir!(), name)
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    dir
  end
end
