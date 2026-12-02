#!/usr/bin/env bash
set -euo pipefail

mkdir -p /opt/app-prod
echo "APP_ENV=production" | tee /opt/app-prod/config.env >/dev/null
sleep 5

echo -e '#!/bin/bash\nwhoami' | tee /opt/app-prod/backdoor.sh >/dev/null
echo "DEBUG_BACKDOOR=true" | tee -a /opt/app-prod/config.env >/dev/null
sleep 2
rm -f /opt/app-prod/backdoor.sh