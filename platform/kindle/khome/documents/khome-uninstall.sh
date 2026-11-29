#!/bin/sh
# Name: khome - Uninstall
# Author: khome
# Make the Kindle start the normal way again. Your books and khome's files stay.
CTL=/mnt/us/khome/bin/khomectl.sh
if [ ! -f "$CTL" ]; then
    echo "khome's files are missing from this Kindle."
    echo "Copy the khome folder from the khome download to the Kindle again."
    exit 1
fi
exec /bin/sh "$CTL" uninstall
