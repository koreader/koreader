#!/bin/sh
# Name: khome - Check Versions
# Author: khome
# Show the Kindle's software version, the khome build it needs, and installed vs latest khome.
CTL=/mnt/us/khome/bin/khomectl.sh
if [ ! -f "$CTL" ]; then
    echo "khome's files are missing from this Kindle."
    echo "Copy the khome folder from the khome download to the Kindle again."
    exit 1
fi
exec /bin/sh "$CTL" check
