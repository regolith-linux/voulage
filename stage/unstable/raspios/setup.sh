#!/bin/bash
# Raspberry Pi OS is Debian plus archive.raspberrypi.com, which replaces some of
# Debian's libraries with its own builds. Packages for Raspberry Pi OS must be
# built against those: Pi's libwlroots-0.18 (0.18.2-3+rpt4) adds fields in the
# middle of public structs without changing the soname, so a sway built against
# Debian's wlroots corrupts the heap on Raspberry Pi OS and crashes at startup.
#
# Sourced by setup() before any package is built. The CI image is Debian's
# (ci-debian:<codename>-<arch>); this adds the Raspberry Pi archive to it and
# upgrades, so that the build dependencies resolve to Raspberry Pi's packages.
if [ ! -f /etc/apt/sources.list.d/raspberrypi.list ]; then
  echo -e "\033[0;34mAdding the Raspberry Pi archive for $CODENAME\033[0m"
  # The key from raspberrypi-archive-keyring: archive.raspberrypi.com/debian/raspberrypi.gpg.key
  # still has the 2012 SHA1 binding signatures, which apt's sqv rejects since 2026-02-01.
  pi_archive=https://archive.raspberrypi.com/debian
  pi_key_fpr=CF8A1AF502A2AA2D763BAE7E82B129927FA3303E
  pi_tmp=$(mktemp -d)
  pi_keyring_deb=$(wget -qO - "$pi_archive/dists/$CODENAME/main/binary-$ARCH/Packages.gz" | gunzip |
    awk '/^Package: raspberrypi-archive-keyring$/ { p = 1 } p && /^Filename: / { print $2; exit }')
  wget -qO "$pi_tmp/keyring.deb" "$pi_archive/$pi_keyring_deb"
  dpkg-deb -x "$pi_tmp/keyring.deb" "$pi_tmp/x"
  if ! gpg --show-keys --with-colons "$pi_tmp/x/usr/share/keyrings/raspberrypi-archive-keyring.pgp" | grep -q "^fpr:*$pi_key_fpr:"; then
    echo "Error: $pi_keyring_deb does not hold the Raspberry Pi archive key $pi_key_fpr" >&2
    exit 1
  fi
  sudo mkdir -p /etc/apt/keyrings
  sudo cp "$pi_tmp/x/usr/share/keyrings/raspberrypi-archive-keyring.pgp" /etc/apt/keyrings/raspberrypi.pgp
  rm -rf "$pi_tmp"
  echo "deb [arch=$ARCH signed-by=/etc/apt/keyrings/raspberrypi.pgp] $pi_archive $CODENAME main" | sudo tee /etc/apt/sources.list.d/raspberrypi.list

  # Regolith's own build dependencies (libtrawldb, ...) come from the raspios
  # archive once it has them (archive_setup_scripts adds it). A new raspios
  # suite starts empty, so also take them from Regolith's Debian archive of the
  # same codename: they don't link any library that Raspberry Pi replaces.
  regolith_component="$COMPONENT"
  if [ "${LOCAL_BUILD:-false}" == "false" ] && [ "$SUITE" == "stable" ]; then
    regolith_component="v$COMPONENT"
  fi
  wget -qO - http://archive.regolith-desktop.com/regolith.key | gpg --dearmor | sudo tee /etc/apt/keyrings/regolith.gpg >/dev/null
  echo "deb [arch=$ARCH signed-by=/etc/apt/keyrings/regolith.gpg] http://archive.regolith-desktop.com/debian/$SUITE $CODENAME $regolith_component" | sudo tee /etc/apt/sources.list.d/regolith-debian.list

  sudo apt-get update
  sudo apt-get -y full-upgrade
fi
