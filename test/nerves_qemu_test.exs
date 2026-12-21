# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesQEMUTest do
  use ExUnit.Case, async: true

  alias NervesQEMU.Command
  alias NervesQEMU.Host
  alias NervesQEMU.Image
  alias NervesQEMU.Machine

  @spec_aarch64 [
    arch: "aarch64",
    machine: "virt",
    cpu: "cortex-a53",
    kernel: "little_loader.elf",
    disk_device: "virtio-blk-device,bus=virtio-mmio-bus.0",
    net_device: "virtio-net-device",
    display_devices: ["virtio-gpu-device"],
    args: ["-global", "virtio-mmio.force-legacy=false"]
  ]

  defp machine(overrides \\ []), do: Machine.new!(Keyword.merge(@spec_aarch64, overrides))

  defp args(opts, machine \\ machine()) do
    Command.args(
      machine,
      Keyword.merge([disk: "/d/disk.img", images: "/sys/images", accel: :tcg], opts)
    )
  end

  # The value that follows each occurrence of an option.
  defp values(args, option) do
    args
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.filter(&(hd(&1) == option))
    |> Enum.map(&List.last/1)
  end

  describe "Machine.new!/1" do
    test "fills in defaults" do
      machine = Machine.new!(arch: :aarch64, disk_device: "virtio-blk-device")

      assert %Machine{arch: "aarch64", machine: "virt", memory: 256, smp: 1, net_device: nil} =
               machine
    end

    test "rejects a description without a disk device" do
      assert_raise ArgumentError, ~r/invalid QEMU machine description/, fn ->
        Machine.new!(arch: "aarch64")
      end
    end

    test "rejects a key it does not know" do
      assert_raise ArgumentError, ~r/invalid QEMU machine description/, fn ->
        Machine.new!(arch: "aarch64", disk_device: "x", disc_device: "y")
      end
    end
  end

  describe "Host.accel/4" do
    test "virtualizes a guest of the host's architecture" do
      assert Host.accel("aarch64", "aarch64", {:unix, :darwin}, fn -> false end) == :hvf
      assert Host.accel("aarch64", "aarch64", {:unix, :linux}, fn -> true end) == :kvm
    end

    test "emulates when KVM cannot be opened" do
      assert Host.accel("aarch64", "aarch64", {:unix, :linux}, fn -> false end) == :tcg
    end

    test "emulates a guest of another architecture" do
      assert Host.accel("aarch64", "x86_64", {:unix, :linux}, fn -> true end) == :tcg
      assert Host.accel("aarch64", "x86_64", {:unix, :darwin}, fn -> true end) == :tcg
    end
  end

  describe "Command.args/2" do
    test "emulates the machine's CPU" do
      args = args([])

      assert values(args, "-machine") == ["virt"]
      assert values(args, "-cpu") == ["cortex-a53"]
      assert values(args, "-m") == ["256M"]
      assert values(args, "-smp") == ["1"]
    end

    test "uses the host's CPU when virtualizing" do
      args = args(accel: :kvm)

      assert values(args, "-machine") == ["virt,accel=kvm"]
      assert values(args, "-cpu") == ["host"]
    end

    test "boots the system's kernel from its images" do
      assert values(args([]), "-kernel") == ["/sys/images/little_loader.elf"]
      assert values(args([], machine(kernel: nil)), "-kernel") == []
    end

    test "attaches the disk to the machine's device" do
      args = args([])

      assert values(args, "-drive") == ["if=none,file=/d/disk.img,format=raw,id=vdisk"]
      assert "virtio-blk-device,bus=virtio-mmio-bus.0,drive=vdisk" in values(args, "-device")
    end

    test "takes the disk format from the extension" do
      assert [drive] = values(args(disk: "/d/disk.qcow2"), "-drive")
      assert drive =~ "format=qcow2"
    end

    test "escapes a comma in a path" do
      assert [drive] = values(args(disk: "/d/a,b.img"), "-drive")
      assert drive =~ "file=/d/a,,b.img,"
    end

    test "forwards ports on the loopback interface" do
      args = args(forward: [{10022, 22}, {8080, 80}], mac: "fe:db:ed:00:00:02")

      assert values(args, "-netdev") == [
               "user,id=eth0,hostfwd=tcp:127.0.0.1:10022-:22,hostfwd=tcp:127.0.0.1:8080-:80"
             ]

      assert "virtio-net-device,netdev=eth0,mac=fe:db:ed:00:00:02" in values(args, "-device")
    end

    test "leaves the network out when asked to, or when the machine has none" do
      assert values(args(network: false), "-netdev") == []
      assert values(args(network: false), "-nic") == ["none"]
      assert values(args([], machine(net_device: nil)), "-netdev") == []
    end

    test "puts the console where it is asked for" do
      assert "-nographic" in args([])
      assert values(args(console: :raw_stdio), "-serial") == ["stdio"]
      assert values(args(console: :raw_stdio), "-monitor") == ["none"]

      assert values(args(console: {:unix, "/tmp/c"}), "-serial") == [
               "unix:/tmp/c,server=on,wait=off"
             ]

      assert values(args(console: {:unix, "/tmp/c"}), "-display") == ["none"]
    end

    test "adds the display devices only for a window" do
      refute "virtio-gpu-device" in values(args([]), "-device")

      args = args(display: true)
      assert "virtio-gpu-device" in values(args, "-device")
      refute "-nographic" in args
      assert values(args, "-serial") == ["mon:stdio"]
    end

    test "overrides memory and CPUs, and passes further arguments on last" do
      args = args(memory: 1024, smp: 4, args: ["-s", "-S"])

      assert values(args, "-m") == ["1024M"]
      assert values(args, "-smp") == ["4"]
      assert Enum.take(args, -2) == ["-s", "-S"]
    end
  end

  describe "Command.to_shell/2" do
    test "puts each option on a line and quotes what a shell would split" do
      assert Command.to_shell("/usr/bin/qemu", ["-m", "256M", "-append", "a b", "-nographic"]) ==
               """
               /usr/bin/qemu \\
                 -m 256M \\
                 -append 'a b' \\
                 -nographic\
               """
    end
  end

  describe "Image" do
    @describetag :tmp_dir

    test "is stale until it holds a firmware at least as new", %{tmp_dir: dir} do
      firmware = Path.join(dir, "app.fw")
      File.write!(firmware, "")
      assert Image.stale?(dir, firmware)

      File.write!(Path.join(dir, "disk.img"), "")
      File.write!(Path.join(dir, "image.term"), "")
      File.touch!(firmware, System.os_time(:second) - 60)
      refute Image.stale?(dir, firmware)

      File.touch!(firmware, System.os_time(:second) + 60)
      assert Image.stale?(dir, firmware)
    end

    test "load!/1 says when there is no image", %{tmp_dir: dir} do
      assert_raise RuntimeError, ~r/no QEMU image in/, fn -> Image.load!(dir) end
    end
  end

  describe "supervise.sh" do
    defp supervise(command) do
      script = Path.join(:code.priv_dir(:nerves_qemu), "supervise.sh")

      Port.open({:spawn_executable, System.find_executable("sh")}, [
        :binary,
        :exit_status,
        args: [script | command]
      ])
    end

    defp alive?(os_pid) do
      match?({_, 0}, System.cmd("kill", ["-0", "#{os_pid}"], stderr_to_stdout: true))
    end

    test "reports the exit status of the command" do
      port = supervise(["sh", "-c", "exit 3"])
      assert_receive {^port, {:exit_status, 3}}, 5_000
    end

    test "stops the command when the port closes" do
      port = supervise(["sh", "-c", "echo $$; exec sleep 600"])
      assert_receive {^port, {:data, pid}}, 5_000
      pid = String.trim(pid)
      assert alive?(pid)

      Port.close(port)

      assert Enum.any?(1..50, fn _ ->
               Process.sleep(100)
               not alive?(pid)
             end)
    end
  end
end
