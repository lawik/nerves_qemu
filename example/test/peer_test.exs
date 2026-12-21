defmodule QemuExample.PeerTest do
  use ExUnit.Case, async: true

  setup do
    image = :persistent_term.get(:peer_image)
    {:ok, peer} = NervesQEMU.Peer.start_link(image: image, peer: %{wait_boot: 120_000})
    %{peer: peer}
  end

  test "runs the firmware's own code", %{peer: peer} do
    assert :peer.call(peer, QemuExample, :hello, []) == :world
  end

  test "is the device, not the host", %{peer: peer} do
    assert :peer.call(peer, Nerves.Runtime.KV, :get_active, ["nerves_fw_product"]) ==
             "qemu_example"

    assert :peer.call(peer, Nerves.Runtime, :mix_target, []) == :qemu_aarch64
  end

  test "guests do not share a disk", %{peer: peer} do
    {:ok, other} =
      NervesQEMU.Peer.start_link(
        image: :persistent_term.get(:peer_image),
        peer: %{wait_boot: 120_000}
      )

    :ok = :peer.call(peer, File, :write, ["/root/mine", "one"])

    assert :peer.call(peer, File, :read, ["/root/mine"]) == {:ok, "one"}
    assert :peer.call(other, File, :read, ["/root/mine"]) == {:error, :enoent}
  end
end
