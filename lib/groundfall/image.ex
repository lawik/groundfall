defmodule Groundfall.Image do
  @moduledoc """
  A guest image: a kernel, an optional initrd and a root filesystem that
  session disks are thin copies of.

  An image is a directory under `<home>/images/` with an `image.json`
  naming its parts. What makes a root filesystem usable is the seed
  contract in `Groundfall.Seed`, not the distribution it was built from.
  `priv/images/alpine/build.sh` builds the default one.
  """

  @enforce_keys [:name, :kernel, :rootfs, :rootfs_format, :cmdline]
  defstruct [:name, :kernel, :initrd, :rootfs, :rootfs_format, :cmdline]

  @type t :: %__MODULE__{
          name: String.t(),
          kernel: Path.t(),
          initrd: Path.t() | nil,
          rootfs: Path.t(),
          rootfs_format: String.t(),
          cmdline: String.t()
        }

  @doc "Loads the image called `name`."
  @spec load(String.t()) :: {:ok, t()} | {:error, String.t()}
  def load(name) do
    dir = Groundfall.Paths.image(name)

    with {:ok, contents} <- File.read(Path.join(dir, "image.json")),
         {:ok, %{"kernel" => kernel, "rootfs" => rootfs, "cmdline" => cmdline} = json} <- Jason.decode(contents) do
      {:ok,
       %__MODULE__{
         name: name,
         kernel: Path.join(dir, kernel),
         initrd: json["initrd"] && Path.join(dir, json["initrd"]),
         rootfs: Path.join(dir, rootfs),
         rootfs_format: json["rootfs_format"] || "raw",
         cmdline: cmdline
       }}
    else
      _missing ->
        {:error, "no usable image #{inspect(name)} in #{dir}; build one with priv/images/alpine/build.sh #{dir}"}
    end
  end
end
