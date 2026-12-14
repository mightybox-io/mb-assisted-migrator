#!/usr/bin/env bash
xcloud_detect() {
  grep -Eq '^database-xcloud/site\.sql$' "$1" &&
    grep -Eq '^htdocs/wp-content/(plugins|themes|uploads)/' "$1"
}
xcloud_load_layout() {
  gridpane_load_layout "$1"
  GRIDPANE_DB_DIR="database-xcloud"
  GRIDPANE_WP_CONFIG_PATH=""
  GRIDPANE_USER_CONFIGS_PATH=""
  report "xCloud backup: bounded SQL and GNU/USTAR WordPress content"
}
xcloud_select_optional_paths() { gridpane_select_optional_paths "$@"; }
xcloud_extract() { gridpane_extract "$@"; }
xcloud_publish_layout() { gridpane_publish_layout; }
