#!/usr/bin/env bash

CI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${CI_DIR}/common.sh"

exit_code=0

echo -e "\n${ANSI_GREEN}shellcheck results${ANSI_RESET}"
"${CI_DIR}/helper_shellchecks.sh" || exit_code=1

echo -e "\\n${ANSI_GREEN}Checking for unscaled sizes${ANSI_RESET}"
# stick `|| true` at the end to prevent Travis exit on failed command
unscaled_size_check=$(grep -nr --include=*.lua --exclude=koptoptions.lua --exclude-dir=base --exclude-dir=luajit-rocks --exclude-dir=install --exclude-dir=keyboardlayouts --exclude-dir=*arm* "\\(padding\\|margin\\|bordersize\\|width\\|height\\|radius\\|linesize\\) = [0-9]\\{1,2\\}" | grep -v '= 0' | grep -v '= [0-9]/[0-9]' | grep -Ev '(default_option_height|default_option_padding)' | grep -v scaleBySize | grep -v 'unscaled_size_check: ignore' || true)
# Also check Geom objects; for legibility two regular expressions rather than
# one enormous indecipharable blob.
unscaled_size_check_geom=$(grep -E -nr --include=*.lua --exclude=gesturerange_spec.lua --exclude-dir=base --exclude-dir=luajit-rocks --exclude-dir=*arm* 'Geom:new{.+ [wh] = [0-9]{1,4}' | grep -Ev '[wh] = 0' | grep -v '= [0-9]/[0-9]' | grep -v scaleBySize || true)

if [ "${unscaled_size_check}" ] || [ "${unscaled_size_check_geom}" ]; then
    echo -e "\\n${ANSI_RED}Warning: it looks like you might be using unscaled sizes.\\nIt is almost always preferable to defer to one of the predefined sizes in ui.size in the following files:${ANSI_RESET}"
    echo "${unscaled_size_check}"
    echo "${unscaled_size_check_geom}"
    exit_code=1
fi

tab_detected=$(grep -P "\\t" --include \*.lua --exclude={dateparser.lua,xml.lua} --recursive {reader,setupkoenv,datastorage}.lua frontend plugins spec || true)
if [ "${tab_detected}" ]; then
    echo -e "\\n${ANSI_RED}Warning: tab character detected. Please use spaces.${ANSI_RESET}"
    echo "${tab_detected}"
    exit_code=1
fi

untagged_todo=$(grep -Pin "[^\-]\-\-(\s+)?@?(todo|fixme|warning)" --include \*.lua --exclude={dateparser.lua,xml.lua} --recursive {reader,setupkoenv,datastorage}.lua frontend plugins spec || true)
if [ "${untagged_todo}" ]; then
    echo -e "\\n${ANSI_RED}Warning: possible improperly tagged todo, fixme or warning detected."
    echo -e "\\n${ANSI_RED}         use --- followed by @todo, @fixme or @warning.${ANSI_RESET}"
    echo "${untagged_todo}"
    exit_code=1
fi

# FocusManager already handles keyboard hotplugs (see FocusManager:onPhysicalKeyboardConnected),
# so classes extending it directly must not declare their own handlers, they would shadow it.
# Append `-- focusmanager_hotplug_check: ignore` to a line to exempt it (the handler then has to chain up to FocusManager's).
focusmanager_hotplug=$(grep -rlE "FocusManager:extend" --include \*.lua frontend plugins | while read -r f; do
    grep -nE '(function\s+\w+[.:]|\w+\.)onPhysicalKeyboard(Connected|Disconnected)' "${f}" /dev/null |
        grep -vE 'FocusManager\.onPhysicalKeyboard(Connected|Disconnected)\s*\(' |
        grep -vE '^[^:]+:[0-9]+:[[:space:]]*--.*onPhysicalKeyboard(Connected|Disconnected).*handled by FocusManager' |
        grep -v 'focusmanager_hotplug_check: ignore'
done || true)
if [ "${focusmanager_hotplug}" ]; then
    echo -e "\n${ANSI_RED}Warning: a FocusManager subclass declares onPhysicalKeyboardConnected/Disconnected.${ANSI_RESET}"
    echo -e "${ANSI_RED}         FocusManager already handles these; if you really must, chain up and add the ignore marker.${ANSI_RESET}"
    echo "${focusmanager_hotplug}"
    exit_code=1
fi

echo -e "\n${ANSI_GREEN}Checking for gettext warnings${ANSI_RESET}"
gettext_output=$(make -o po pot 2>&1)
gettext_exit_code=$?
printf '%s\n' "${gettext_output}"
if [ ${gettext_exit_code} -ne 0 ]; then
    exit_code=1
elif grep -q '^xgettext: warning:' <<<"${gettext_output}"; then
    echo -e "\n${ANSI_RED}Warning: xgettext reported warnings.${ANSI_RESET}"
    exit_code=1
fi

echo -e "\n${ANSI_GREEN}Luacheck results${ANSI_RESET}"
luacheck ${PARALLEL_JOBS:+-j "${PARALLEL_JOBS}"} -q {reader,setupkoenv,datastorage}.lua frontend plugins spec platform/remarkable/qtfb_keep_alive.lua || exit_code=1

exit ${exit_code}
