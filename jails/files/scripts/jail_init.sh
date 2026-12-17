#!/bin/sh

if TMPDIR=/dev/null ASSUME_ALWAYS_YES=yes \
    PACKAGESITE=file:///nonexistent \
    jexec "${JAIL_NAME}" pkg info -x 'pkg(-devel)?$' > /dev/null 2>&1; then
  echo "===>>> pkg is already installed"
else
  echo "===>>> pkg is not installed, bootstrapping ..."
  jexec "${JAIL_NAME}" pkg bootstrap
fi

[ -z "${PKG_SALT}" ] && PKG_SALT="$(jexec ${JAIL_NAME} pkg search -q -x '^py[0-9]{2,3}-salt-' | sort -u -t '-' -k3.1n,3.4n -k 1.3n,1.5n | tail -1)"

echo "===>>> SaltStack pkg: ${PKG_SALT}"

jexec "${JAIL_NAME}" << EOF
pkg install ${PKG_SALT}
pkg search -qx "py[0-9]{3}-saltext\.(freebsd|zfs)-" | xargs pkg install -y 
cp /usr/local/etc/salt/minion.sample /usr/local/etc/salt/minion
mkdir /var/log/salt
mkdir -p /usr/local/etc/salt/minion.d
sed -i '' "s/^#default_include:.*/default_include: minion.d\/\*.conf/" /usr/local/etc/salt/minion
EOF

cat << EOF > "${JAIL_ROOT}/usr/local/etc/salt/minion.d/10-main.conf"
id: ${MINION_ID}
master: ${SALT_MASTER}
ipv6: False
log_file: /var/log/salt/minion
log_level: warning
log_level_logfile: info
hash_type: sha256
EOF

jexec "${JAIL_NAME}" << EOF
if ! service salt_minion status > /dev/null 2>&1; then
  service salt_minion onestart
fi
sleep 3
pkg audit -F || exit 0
EOF
