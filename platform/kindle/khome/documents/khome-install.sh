#!/bin/sh
# Name: khome - Install
# Author: khome
# Start khome when the Kindle starts. Safe to run again: it repairs whatever is missing.
CTL=/mnt/us/khome/bin/khomectl.sh
if [ ! -f "$CTL" ]; then
    echo "khome's files are missing from this Kindle."
    echo "Copy the khome folder from the khome download to the Kindle again."
    exit 1
fi
exec /bin/sh "$CTL" install
