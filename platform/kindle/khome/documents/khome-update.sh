#!/bin/sh
# Name: khome - Update
# Author: khome
# Download and install the latest khome (needs Wi-Fi). Keeps your settings and books.
CTL=/mnt/us/khome/bin/khomectl.sh
if [ ! -f "$CTL" ]; then
    echo "khome's files are missing from this Kindle."
    echo "Copy the khome folder from the khome download to the Kindle again."
    exit 1
fi
exec /bin/sh "$CTL" update
