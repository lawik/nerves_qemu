# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesQEMU.Host do
  @moduledoc """
  What the machine running QEMU can do for a guest.
  """

  @type accel() :: :kvm | :hvf | :tcg

  @doc """
  The fastest way this host can run a guest of the given architecture.

  A guest is only virtualized when it has the host's architecture: `:hvf` on
  macOS and `:kvm` on Linux when `/dev/kvm` can be opened. Anything else is
  emulated with `:tcg`, which works everywhere and is slow.
  """
  @spec accel(String.t()) :: accel()
  def accel(guest_arch) do
    accel(guest_arch, arch(), :os.type(), &kvm_usable?/0)
  end

  @doc false
  @spec accel(String.t(), String.t(), {atom(), atom()}, (-> boolean())) :: accel()
  def accel(guest_arch, host_arch, os, kvm?) do
    cond do
      guest_arch != host_arch -> :tcg
      os == {:unix, :darwin} -> :hvf
      os == {:unix, :linux} and kvm?.() -> :kvm
      true -> :tcg
    end
  end

  @doc """
  The host's architecture, named the way QEMU names it.
  """
  @spec arch() :: String.t()
  def arch() do
    :erlang.system_info(:system_architecture)
    |> to_string()
    |> String.split("-", parts: 2)
    |> hd()
    |> normalize_arch()
  end

  defp normalize_arch("arm64"), do: "aarch64"
  defp normalize_arch("amd64"), do: "x86_64"
  defp normalize_arch(arch), do: arch

  # Having the device is not enough. Access is usually granted through the
  # kvm group, and QEMU exits rather than falling back when it is refused.
  defp kvm_usable?() do
    case File.open("/dev/kvm", [:read, :write]) do
      {:ok, file} ->
        File.close(file)
        true

      {:error, _} ->
        false
    end
  end

  @doc """
  Finds the QEMU binary for a guest architecture.
  """
  @spec qemu(String.t()) :: {:ok, Path.t()} | {:error, String.t()}
  def qemu(guest_arch) do
    name = "qemu-system-#{guest_arch}"

    case System.find_executable(name) do
      nil -> {:error, "#{name} is not on the PATH. #{install_hint()}"}
      path -> {:ok, path}
    end
  end

  defp install_hint() do
    case :os.type() do
      {:unix, :darwin} -> "Install it with `brew install qemu`."
      _ -> "Install QEMU with your package manager, for example `apt install qemu-system-arm`."
    end
  end
end
