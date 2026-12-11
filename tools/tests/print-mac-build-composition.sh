#!/bin/sh
if [ "$#" -eq 0 ]; then
  printf '%s\n' "${SC_MAC_GUI_COMPOSITION:-unset}"
else
  printf '%s %s\n' "${SC_MAC_GUI_COMPOSITION:-unset}" "$*"
fi
