# The tests run on the host and boot firmware that was built for the target.
# Each of these builds one and writes it to a disk image, once for the whole
# run. Every guest then boots from a copy-on-write overlay of that image.
#
# The console firmware is the ordinary one, with IEx on its console. The peer
# firmware starts its BEAM through peer_bridge instead. See NervesQEMU.Peer.
Mix.shell().info("Building firmware for the QEMU guests...")

:persistent_term.put(:console_image, NervesQEMU.Image.build!(target: :qemu_aarch64))
:persistent_term.put(:peer_image, NervesQEMU.Image.build!(target: :qemu_aarch64, env: :peer))

ExUnit.start()
