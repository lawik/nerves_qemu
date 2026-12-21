defmodule QemuExample.ConsoleTest do
  use ExUnit.Case, async: true

  alias NervesQEMU.VM

  setup do
    image = :persistent_term.get(:console_image)
    %{vm: start_supervised!({VM, image: image, forward: [22]})}
  end

  test "boots to an IEx prompt that answers", %{vm: vm} do
    assert {:ok, _} = VM.await_console(vm, "iex(1)>", 120_000)

    :ok = VM.write(vm, ~s|Nerves.Runtime.KV.get_active("nerves_fw_product")\n|)

    assert {:ok, output} = VM.await_console(vm, "iex(2)>")
    assert output =~ ~s|"qemu_example"|
  end

  test "the guest's SSH server is reachable from the host", %{vm: vm} do
    assert {:ok, _} = VM.await_console(vm, "iex(1)>", 120_000)
    port = VM.host_port(vm, 22)

    # The forward exists from the start, but sshd comes up a moment after
    # the prompt does.
    assert "SSH-2.0-" <> _ = ssh_banner(port, 50)
  end

  test "powering off ends QEMU", %{vm: vm} do
    assert {:ok, _} = VM.await_console(vm, "iex(1)>", 120_000)

    :ok = VM.write(vm, "Nerves.Runtime.poweroff()\n")

    assert {:ok, 0} = VM.await_exit(vm, 60_000)
  end

  defp ssh_banner(_port, 0), do: flunk("sshd never answered")

  defp ssh_banner(port, attempts) do
    with {:ok, socket} <- :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false]),
         {:ok, banner} <- :gen_tcp.recv(socket, 0, 2_000) do
      :gen_tcp.close(socket)
      banner
    else
      _ ->
        Process.sleep(200)
        ssh_banner(port, attempts - 1)
    end
  end
end
