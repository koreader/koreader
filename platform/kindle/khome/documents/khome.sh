#!/bin/sh
# Name: khome
# Author: khome
# Switch from the Kindle's own interface to khome.
CTL=/mnt/us/khome/bin/khomectl.sh
if [ ! -f "$CTL" ]; then
    echo "khome's files are missing from this Kindle."
    echo "Copy the khome folder from the khome download to the Kindle again."
    exit 1
fi
exec /bin/sh "$CTL" start
