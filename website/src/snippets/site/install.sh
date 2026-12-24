os=$(uname -s | tr A-Z a-z)
cpu=$(uname -m); [ "$cpu" = aarch64 ] && cpu=arm64
url=https://github.com/azutoolkit/azu_cli/releases/latest/download
curl -fL "$url/azu-$os-$cpu.tar.gz" | tar -xz azu
mkdir -p ~/.local/bin   # must be on your PATH
install -m 755 azu ~/.local/bin/azu && rm azu
