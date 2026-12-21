# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesQEMU.Image do
  @moduledoc """
  A firmware written to a disk image, with what is needed to boot it.

  An image lives in a directory of its own:

    * `disk.img` - the firmware as `fwup` writes it to an SD card
    * `image.term` - the machine it runs on and where its bootloader is

  The directory is all `NervesQEMU.VM` and `NervesQEMU.Peer` need, so a test
  run on the host can boot firmware that was built for another Mix target.
  Each device of `mix nerves.qemu` is one, and `build!/1` makes one from a
  test helper.
  """

  alias NervesQEMU.Machine

  @enforce_keys [:dir, :disk, :machine]
  defstruct [:dir, :disk, :machine, :images, :firmware]

  @type t() :: %__MODULE__{
          dir: Path.t(),
          disk: Path.t(),
          machine: Machine.t(),
          images: Path.t() | nil,
          firmware: Path.t() | nil
        }

  @disk "disk.img"
  @description "image.term"

  @doc """
  Writes `firmware` to a fresh disk image in `dir`.

  Anything a previous image in `dir` held is gone afterwards, the way it is
  when an SD card is burned again.

  ## Options

    * `:firmware` - the `.fw` file. Required.
    * `:machine` - a `NervesQEMU.Machine` or the keyword list for one.
      Required.
    * `:images` - the Nerves system's `images` directory. Required when the
      machine names a kernel.
  """
  @spec create!(Path.t(), keyword()) :: t()
  def create!(dir, opts) do
    firmware = opts |> Keyword.fetch!(:firmware) |> Path.expand()
    machine = opts |> Keyword.fetch!(:machine) |> Machine.new!()
    images = if images = opts[:images], do: Path.expand(images)
    dir = Path.expand(dir)
    disk = Path.join(dir, @disk)

    File.mkdir_p!(dir)
    _ = File.rm(disk)
    fwup!(["-a", "-q", "-i", firmware, "-d", disk, "-t", "complete"], disk)

    describe(%__MODULE__{
      dir: dir,
      disk: disk,
      machine: machine,
      images: images,
      firmware: firmware
    })
  end

  @doc """
  Loads the image that `create!/2` left in `dir`.
  """
  @spec load!(Path.t()) :: t()
  def load!(dir) do
    dir = Path.expand(dir)

    case :file.consult(Path.join(dir, @description)) do
      {:ok, [description]} ->
        %__MODULE__{
          dir: dir,
          disk: Path.join(dir, @disk),
          machine: Machine.new!(description.machine),
          images: description.images,
          firmware: description.firmware
        }

      {:error, reason} ->
        raise "no QEMU image in #{dir}: #{:file.format_error(reason)}"
    end
  end

  @doc """
  Whether the image in `dir` is missing or holds an older firmware than
  `firmware`.
  """
  @spec stale?(Path.t(), Path.t()) :: boolean()
  def stale?(dir, firmware) do
    # The disk changes whenever a guest runs, so the description is what says
    # when firmware was last written to it.
    with true <- File.exists?(Path.join(dir, @disk)),
         {:ok, %{mtime: written}} <- File.stat(Path.join(dir, @description), time: :posix),
         {:ok, %{mtime: firmware}} <- File.stat(firmware, time: :posix) do
      firmware > written
    else
      _ -> true
    end
  end

  @doc """
  Upgrades the image in `dir` to `firmware`, the way a running device is
  upgraded.

  This runs the firmware's `upgrade` task against the disk, so the new
  firmware goes to the inactive slot and what the device stored is kept.
  """
  @spec upgrade!(Path.t(), keyword()) :: t()
  def upgrade!(dir, opts) do
    firmware = opts |> Keyword.fetch!(:firmware) |> Path.expand()
    machine = opts |> Keyword.fetch!(:machine) |> Machine.new!()
    images = if images = opts[:images], do: Path.expand(images)
    dir = Path.expand(dir)
    disk = Path.join(dir, @disk)

    fwup!(["-a", "-q", "-i", firmware, "-d", disk, "-t", "upgrade"], disk)

    describe(%__MODULE__{
      dir: dir,
      disk: disk,
      machine: machine,
      images: images,
      firmware: firmware
    })
  end

  defp fwup!(args, disk) do
    fwup = System.find_executable("fwup") || raise "fwup is not on the PATH. Install fwup."

    case System.cmd(fwup, args, stderr_to_stdout: true) do
      {_, 0} -> :ok
      {output, status} -> raise "fwup failed with status #{status} writing #{disk}:\n#{output}"
    end
  end

  defp describe(%__MODULE__{} = image) do
    description = %{
      machine: image.machine |> Map.from_struct() |> Map.to_list(),
      images: image.images,
      firmware: image.firmware
    }

    File.write!(Path.join(image.dir, @description), :io_lib.format("~tp.~n", [description]))
    image
  end

  @doc """
  Builds the firmware of a Nerves project and returns an image of it.

  This is for a test helper. Tests run on the host, where Mix knows nothing
  about the target's firmware or its Nerves system, so this runs
  `mix firmware` and `mix nerves.qemu --prepare` as the target would.

  ## Options

    * `:target` - the `MIX_TARGET` to build for. Required.
    * `:env` - the `MIX_ENV` to build in. Defaults to `"dev"`.
    * `:cd` - the Nerves project. Defaults to the current directory.
    * `:dir` - where the image goes. Defaults to `tmp/nerves_qemu/<target>_<env>`
      in the project.
    * `:firmware` - set to `false` to use the firmware that is already built.
  """
  @spec build!(keyword()) :: t()
  def build!(opts) do
    target = opts |> Keyword.fetch!(:target) |> to_string()
    mix_env = opts |> Keyword.get(:env, "dev") |> to_string()
    cd = opts |> Keyword.get(:cd, File.cwd!()) |> Path.expand()

    dir =
      opts
      |> Keyword.get_lazy(:dir, fn ->
        Path.join(["tmp", "nerves_qemu", "#{target}_#{mix_env}"])
      end)
      |> Path.expand(cd)

    env = [{"MIX_TARGET", target}, {"MIX_ENV", mix_env}]

    if Keyword.get(opts, :firmware, true) do
      mix!(["firmware"], cd, env)
    end

    mix!(["nerves.qemu", "--prepare", "--fresh", "--image-dir", dir], cd, env)
    load!(dir)
  end

  defp mix!(args, cd, env) do
    case System.cmd("mix", args, cd: cd, env: env, stderr_to_stdout: true) do
      {_, 0} ->
        :ok

      {output, status} ->
        raise "`mix #{Enum.join(args, " ")}` failed with status #{status} in #{cd}:\n#{output}"
    end
  end
end
