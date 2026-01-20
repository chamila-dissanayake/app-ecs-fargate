#!/usr/bin/env bash

# Logs script actions to standard locations
exec > >(tee /var/log/user-data.log|logger -t user-data -s 2>/dev/console) 2>&1
set -x

ENVIRONMENT=${environment}
ROLE=${role}

hostnamectl set-hostname "${environment}-${role}"

# update motd
echo "#!/bin/sh
cat << EOF

Your banner goes here
====================================================================
Welcome to the ${ENVIRONMENT^^} ${ROLE^^} server.
====================================================================

EOF" > /etc/update-motd.d/40-banner
chmod 755 /etc/update-motd.d/40-banner
/usr/sbin/update-motd
# update motd, end of section

# setup crontab to reboot and enable new kernel live patching, https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/al2-live-patching.html
/usr/bin/crontab -l | { /usr/bin/cat; /usr/bin/echo "0 1 1 */2 * /usr/sbin/reboot # reboot every other month for kernel live patching"; } | /usr/bin/crontab -
