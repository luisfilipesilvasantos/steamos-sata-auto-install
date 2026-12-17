#!/bin/bash
# Patch a COPY of the SteamOS recovery image so that:
#  1. repair_device.sh targets a SATA SSD instead of /dev/nvme0n1
#  2. the NVMe sanitize step is disabled
#  3. on boot, the recovery desktop auto-runs the installer once,
#     detects the single internal disk, wipes it, installs SteamOS
#     and powers off. Remove the USB stick before powering on again.
# Usage: patch-steamos-image.sh /path/to/steamos-copy.img
#
# Partition discovery reads the GPT/MBR table with python3 and mounts
# each partition by byte offset. It does NOT rely on /dev/loopNpM
# partition devices, which often do not appear inside WSL.
set -euo pipefail

IMG="${1:-}"
if [ -z "$IMG" ] || [ ! -f "$IMG" ]; then
  echo "ERRO: imagem nao encontrada: $IMG"
  exit 1
fi

echo "A pedir sudo no WSL (a password e a do Ubuntu)..."
sudo -v

MNT="/tmp/steamos-patch-mnt"
LOOPPART=""
cleanup() {
  if mountpoint -q "$MNT" 2>/dev/null; then
    sudo umount "$MNT" || true
  fi
  if [ -n "$LOOPPART" ]; then
    sudo losetup -d "$LOOPPART" 2>/dev/null || true
  fi
}
trap cleanup EXIT
mkdir -p "$MNT"

echo "A ler a tabela de particoes da imagem..."
PARTS="$(python3 - "$IMG" <<'PYEOF'
import struct, sys
path = sys.argv[1]
with open(path, "rb") as f:
    data = f.read(1024 * 1024)
sector = 512
# GPT: header at LBA 1
if data[sector:sector+8] == b"EFI PART":
    entries_lba = struct.unpack_from("<Q", data, sector + 72)[0]
    count = struct.unpack_from("<I", data, sector + 80)[0]
    entry_size = struct.unpack_from("<I", data, sector + 84)[0]
    with open(path, "rb") as f:
        f.seek(entries_lba * sector)
        entries = f.read(count * entry_size)
    idx = 0
    for i in range(count):
        e = entries[i*entry_size:(i+1)*entry_size]
        if len(e) < 56 or e[:16] == b"\x00" * 16:
            continue
        first, last = struct.unpack_from("<QQ", e, 32)
        idx += 1
        print(idx, first, last - first + 1)
else:
    # MBR fallback
    idx = 0
    for i in range(4):
        e = data[446 + i*16:446 + (i+1)*16]
        ptype = e[4]
        start, size = struct.unpack_from("<II", e, 8)
        if ptype and size:
            idx += 1
            print(idx, start, size)
PYEOF
)"
if [ -z "$PARTS" ]; then
  echo "ERRO: nao consegui ler nenhuma particao da imagem."
  exit 1
fi
echo "Particoes na imagem (numero inicio_setores tamanho_setores):"
echo "$PARTS"

FOUND_REL=""
FOUND_FS=""
FOUND_OFFSET=""
FOUND_SIZE=""
FOUND_VIA="mount"
while read -r PNUM PSTART PSIZE; do
  OFFSET=$((PSTART * 512))
  SIZELIMIT=$((PSIZE * 512))
  if ! LOOPPART="$(sudo losetup -f --show -o "$OFFSET" --sizelimit "$SIZELIMIT" "$IMG" 2>/dev/null)"; then
    echo "Particao $PNUM: nao consegui ligar em loop, a saltar."
    LOOPPART=""
    continue
  fi
  FSTYPE="$(sudo blkid -o value -s TYPE "$LOOPPART" 2>/dev/null || true)"
  LABEL="$(sudo blkid -o value -s LABEL "$LOOPPART" 2>/dev/null || true)"
  echo "Particao $PNUM: tipo=${FSTYPE:-desconhecido} etiqueta=${LABEL:-sem} tamanho=$((SIZELIMIT / 1048576)) MiB"
  REL=""
  VIA="mount"
  MOUNTED=0
  if [ -n "$FSTYPE" ]; then
    if sudo mount -o ro "$LOOPPART" "$MNT" 2>/tmp/steamos-mount-err.txt; then
      MOUNTED=1
    elif [ "$FSTYPE" = "ext4" ] && sudo mount -t ext4 -o ro,noload "$LOOPPART" "$MNT" 2>>/tmp/steamos-mount-err.txt; then
      MOUNTED=1
    fi
  fi
  if [ "$MOUNTED" = "1" ]; then
    echo "  Conteudo: $(ls "$MNT" 2>/dev/null | head -n 20 | tr '\n' ' ')"
    if [ -f "$MNT/deck/tools/repair_device.sh" ]; then
      REL="deck"
    elif [ -f "$MNT/home/deck/tools/repair_device.sh" ]; then
      REL="home/deck"
    else
      HIT="$(sudo find "$MNT" -maxdepth 6 -path '*/deck/tools/repair_device.sh' 2>/dev/null | head -n1 || true)"
      if [ -n "$HIT" ]; then
        REL="${HIT#$MNT/}"
        REL="${REL%/tools/repair_device.sh}"
      fi
    fi
    sudo umount "$MNT"
  elif [ "$FSTYPE" = "ext4" ]; then
    echo "  Nao montou: $(tail -n 1 /tmp/steamos-mount-err.txt 2>/dev/null)"
    echo "  A ler com debugfs, sem montar..."
    echo "  Conteudo: $(sudo debugfs -R 'ls -p /' "$LOOPPART" 2>/dev/null | awk -F/ '{print $6}' | tr '\n' ' ')"
    if sudo debugfs -R 'stat /deck/tools/repair_device.sh' "$LOOPPART" 2>/dev/null | grep -q '^Inode:'; then
      REL="deck"; VIA="debugfs"
    elif sudo debugfs -R 'stat /home/deck/tools/repair_device.sh' "$LOOPPART" 2>/dev/null | grep -q '^Inode:'; then
      REL="home/deck"; VIA="debugfs"
    fi
  else
    echo "  Nao montou (tipo nao suportado ou vazio), a saltar."
  fi
  sudo losetup -d "$LOOPPART" 2>/dev/null || true
  LOOPPART=""
  if [ -n "$REL" ]; then
    echo "  repair_device.sh encontrado aqui, pasta $REL"
    if [ "$FSTYPE" = "ext4" ]; then
      FOUND_REL="$REL"; FOUND_FS="$FSTYPE"; FOUND_VIA="$VIA"
      FOUND_OFFSET="$OFFSET"; FOUND_SIZE="$SIZELIMIT"
      break
    fi
    if [ -z "$FOUND_REL" ]; then
      FOUND_REL="$REL"; FOUND_FS="$FSTYPE"; FOUND_VIA="$VIA"
      FOUND_OFFSET="$OFFSET"; FOUND_SIZE="$SIZELIMIT"
    fi
  fi
done <<EOF
$PARTS
EOF

if [ -z "$FOUND_REL" ]; then
  echo "ERRO: nao encontrei deck/tools/repair_device.sh em nenhuma particao."
  echo "Ve a lista de particoes e conteudos acima. Nada foi gravado na pen."
  exit 1
fi

# Ficheiros a instalar, gerados uma vez para os dois metodos.
cat > /tmp/steamos-auto-install.sh <<'AUTOEOF'
#!/bin/bash
# SteamOS auto-install for a single internal SATA SSD.
# Runs once from the recovery desktop autostart.
# Safety: aborts unless exactly one non-removable disk besides
# the boot USB stick is present. That disk is wiped.
exec > >(tee -a /home/deck/auto-install.log) 2>&1
echo "=== SteamOS auto-install SATA: $(date) ==="

# Remove the autostart entry first, so booting again with the
# USB stick inserted does not reinstall.
rm -f /home/deck/.config/autostart/steamos-auto-install.desktop

echo "A esperar 5 segundos. Fecha esta janela para cancelar."
sleep 5

HOME_SRC="$(findmnt -no SOURCE /home 2>/dev/null || true)"
BOOT_DISK=""
if [ -n "$HOME_SRC" ]; then
  BOOT_DISK="$(lsblk -no PKNAME "$HOME_SRC" 2>/dev/null | head -n1 || true)"
fi
echo "Disco da pen de arranque: ${BOOT_DISK:-desconhecido}"
lsblk -o NAME,SIZE,TYPE,RM,TRAN,MODEL

mapfile -t CANDIDATES < <(lsblk -dnb -o NAME,TYPE,RM,SIZE | awk '$2=="disk" && $3==0 && $4>=16000000000 {print $1}')
TARGETS=()
for NAME in "${CANDIDATES[@]}"; do
  if [ "$NAME" != "$BOOT_DISK" ]; then
    TARGETS+=("$NAME")
  fi
done

if [ "${#TARGETS[@]}" -ne 1 ]; then
  echo "ERRO: esperava exatamente 1 disco interno alem da pen, encontrei ${#TARGETS[@]}: ${TARGETS[*]:-nenhum}"
  echo "Nada foi apagado. Desliga os outros discos e usa o icone Wipe Device manualmente."
  sleep 60
  exit 1
fi

TARGET="/dev/${TARGETS[0]}"
echo "Disco de destino detetado: $TARGET"
lsblk -o NAME,SIZE,TYPE,MODEL "$TARGET"
echo "ATENCAO: $TARGET vai ser apagado e o SteamOS instalado. Nao desligues o PC."
sleep 5

cd /home/deck/tools || exit 1
cp -a repair_device.sh repair_device.sh.orig 2>/dev/null || true
sed -i "s|^DISK=.*|DISK=$TARGET|" repair_device.sh
sed -i 's|^DISK_SUFFIX=p|DISK_SUFFIX=|' repair_device.sh
sed -i -E 's/^[[:space:]]*sanitize_all[[:space:]]*$/# sanitize_all/' repair_device.sh
echo "Script do instalador depois do patch:"
grep -nE '^DISK=|^DISK_SUFFIX=|sanitize_all' repair_device.sh || true
if ! grep -q "^DISK=$TARGET\$" repair_device.sh; then
  echo "ERRO: DISK nao ficou $TARGET. Nada foi apagado."
  sleep 60
  exit 1
fi

export NOPROMPT=1
export POWEROFF=1
export REBOOTPROMPT=0
echo "A instalar o SteamOS em $TARGET. Pode demorar 10 a 30 minutos."
echo "No fim o PC desliga sozinho. Depois retira a pen e liga o PC."
sudo ./repair_device.sh all
STATUS=$?
echo "repair_device.sh terminou com codigo $STATUS em $(date)"
if [ "$STATUS" -eq 0 ]; then
  echo "Instalacao concluida. A desligar em 10 segundos. Retira a pen antes de ligar outra vez."
  sleep 10
  systemctl poweroff || sudo poweroff
else
  echo "A instalacao falhou. O desktop fica aberto para veres o erro acima."
  sleep 60
fi
AUTOEOF
cat > /tmp/steamos-auto-install.desktop <<'DESKEOF'
[Desktop Entry]
Type=Application
Name=SteamOS Auto Install SATA
Comment=Instala o SteamOS no SSD SATA interno e desliga
Exec=konsole --hold -e /home/deck/tools/auto_install_sata.sh
Terminal=false
OnlyShowIn=KDE;
X-KDE-autostart-phase=2
DESKEOF
chmod +x /tmp/steamos-auto-install.sh
bash -n /tmp/steamos-auto-install.sh

apply_sed() {
  sed -i 's|^DISK=/dev/nvme0n1|DISK=/dev/sda|' "$1"
  sed -i 's|^DISK_SUFFIX=p|DISK_SUFFIX=|' "$1"
  sed -i -E 's/^[[:space:]]*sanitize_all[[:space:]]*$/# sanitize_all/' "$1"
}
verify_patch() {
  echo "Verificacao do patch:"
  grep -nE '^DISK=|^DISK_SUFFIX=|sanitize_all' "$1" || true
  if ! grep -q '^DISK=/dev/sda' "$1"; then
    echo "ERRO: DISK nao ficou /dev/sda. A abortar."
    exit 1
  fi
  if grep -q '^DISK_SUFFIX=p' "$1"; then
    echo "ERRO: DISK_SUFFIX continua com p. A abortar."
    exit 1
  fi
}

LOOPPART="$(sudo losetup -f --show -o "$FOUND_OFFSET" --sizelimit "$FOUND_SIZE" "$IMG")"

if [ "$FOUND_VIA" = "debugfs" ]; then
  echo "A corrigir a particao home com debugfs (sem montar)..."
  DECK_PATH="/$FOUND_REL"
  TOOLS_PATH="$DECK_PATH/tools"
  dbg() { sudo debugfs -w -R "$1" "$LOOPPART" >/dev/null 2>&1 || true; }
  dbg_ro() { sudo debugfs -R "$1" "$LOOPPART" 2>/dev/null || true; }

  rm -f /tmp/repair_device.orig.sh /tmp/repair_device.patched.sh
  dbg_ro "dump $TOOLS_PATH/repair_device.sh /tmp/repair_device.orig.sh"
  if [ ! -s /tmp/repair_device.orig.sh ]; then
    echo "ERRO: nao consegui extrair o repair_device.sh com debugfs."
    exit 1
  fi
  cp /tmp/repair_device.orig.sh /tmp/repair_device.patched.sh
  apply_sed /tmp/repair_device.patched.sh
  verify_patch /tmp/repair_device.patched.sh

  if ! dbg_ro "stat $TOOLS_PATH/repair_device.sh.orig" | grep -q '^Inode:'; then
    dbg "write /tmp/repair_device.orig.sh $TOOLS_PATH/repair_device.sh.orig"
    dbg "sif $TOOLS_PATH/repair_device.sh.orig mode 0100755"
    dbg "sif $TOOLS_PATH/repair_device.sh.orig uid 1000"
    dbg "sif $TOOLS_PATH/repair_device.sh.orig gid 1000"
  fi
  dbg "rm $TOOLS_PATH/repair_device.sh"
  dbg "write /tmp/repair_device.patched.sh $TOOLS_PATH/repair_device.sh"
  dbg "sif $TOOLS_PATH/repair_device.sh mode 0100755"
  dbg "sif $TOOLS_PATH/repair_device.sh uid 1000"
  dbg "sif $TOOLS_PATH/repair_device.sh gid 1000"

  echo "A instalar o arranque automatico do instalador..."
  dbg "mkdir $DECK_PATH/.config"
  dbg "mkdir $DECK_PATH/.config/autostart"
  dbg "sif $DECK_PATH/.config uid 1000"
  dbg "sif $DECK_PATH/.config gid 1000"
  dbg "sif $DECK_PATH/.config/autostart uid 1000"
  dbg "sif $DECK_PATH/.config/autostart gid 1000"
  dbg "rm $TOOLS_PATH/auto_install_sata.sh"
  dbg "write /tmp/steamos-auto-install.sh $TOOLS_PATH/auto_install_sata.sh"
  dbg "sif $TOOLS_PATH/auto_install_sata.sh mode 0100755"
  dbg "sif $TOOLS_PATH/auto_install_sata.sh uid 1000"
  dbg "sif $TOOLS_PATH/auto_install_sata.sh gid 1000"
  dbg "rm $DECK_PATH/.config/autostart/steamos-auto-install.desktop"
  dbg "write /tmp/steamos-auto-install.desktop $DECK_PATH/.config/autostart/steamos-auto-install.desktop"
  dbg "sif $DECK_PATH/.config/autostart/steamos-auto-install.desktop mode 0100644"
  dbg "sif $DECK_PATH/.config/autostart/steamos-auto-install.desktop uid 1000"
  dbg "sif $DECK_PATH/.config/autostart/steamos-auto-install.desktop gid 1000"

  echo "A verificar o que ficou gravado na particao..."
  rm -f /tmp/repair_device.check.sh
  dbg_ro "dump $TOOLS_PATH/repair_device.sh /tmp/repair_device.check.sh"
  verify_patch /tmp/repair_device.check.sh
  if ! dbg_ro "stat $TOOLS_PATH/auto_install_sata.sh" | grep -q '^Inode:'; then
    echo "ERRO: auto_install_sata.sh nao ficou na particao."
    exit 1
  fi
  if ! dbg_ro "stat $DECK_PATH/.config/autostart/steamos-auto-install.desktop" | grep -q '^Inode:'; then
    echo "ERRO: ficheiro de autostart nao ficou na particao."
    exit 1
  fi
  sync
  sudo losetup -d "$LOOPPART"
  LOOPPART=""
  echo "PATCH OK: imagem pronta para gravar na pen."
  exit 0
fi

echo "A montar a particao encontrada para escrita ($FOUND_FS, pasta $FOUND_REL)..."
sudo mount "$LOOPPART" "$MNT"
if [ "$FOUND_FS" = "btrfs" ]; then
  sudo btrfs property set "$MNT" ro false || true
fi

DECK_DIR="$MNT/$FOUND_REL"
TOOLS_DIR="$DECK_DIR/tools"
REPAIR="$TOOLS_DIR/repair_device.sh"

if [ ! -f "$REPAIR.orig" ]; then
  sudo cp -a "$REPAIR" "$REPAIR.orig"
fi

echo "A aplicar o patch SATA ao repair_device.sh..."
sudo cp "$REPAIR" /tmp/repair_device.patched.sh
apply_sed /tmp/repair_device.patched.sh
verify_patch /tmp/repair_device.patched.sh
sudo cp /tmp/repair_device.patched.sh "$REPAIR"
sudo chmod +x "$REPAIR"

echo "A instalar o arranque automatico do instalador..."
sudo mkdir -p "$DECK_DIR/.config/autostart"
sudo cp /tmp/steamos-auto-install.sh "$TOOLS_DIR/auto_install_sata.sh"
sudo cp /tmp/steamos-auto-install.desktop "$DECK_DIR/.config/autostart/steamos-auto-install.desktop"
sudo chmod +x "$TOOLS_DIR/auto_install_sata.sh"
sudo chown -R 1000:1000 "$DECK_DIR/.config" "$TOOLS_DIR/auto_install_sata.sh" 2>/dev/null || true

if [ ! -x "$TOOLS_DIR/auto_install_sata.sh" ]; then
  echo "ERRO: auto_install_sata.sh nao ficou executavel."
  exit 1
fi
if [ ! -f "$DECK_DIR/.config/autostart/steamos-auto-install.desktop" ]; then
  echo "ERRO: ficheiro de autostart nao foi criado."
  exit 1
fi

sync
if [ "$FOUND_FS" = "btrfs" ]; then
  sudo btrfs property set "$MNT" ro true || true
fi
sudo umount "$MNT"
sudo losetup -d "$LOOPPART"
LOOPPART=""

echo "PATCH OK: imagem pronta para gravar na pen."
