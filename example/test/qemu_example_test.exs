defmodule QemuExampleTest do
  use ExUnit.Case
  doctest QemuExample

  test "greets the world" do
    assert QemuExample.hello() == :world
  end
end
