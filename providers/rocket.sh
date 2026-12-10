#!/usr/bin/env bash
rocket_detect() {
  grep -Eq '^database-rocket/site\.sql$' "$1" &&
    grep -Eq '^htdocs/wp-content/(plugins|themes|uploads)/' "$1"
}
rocket_load_layout() {
  gridpane_load_layout "$1"
  GRIDPANE_DB_DIR="database-rocket"
  GRIDPANE_WP_CONFIG_PATH=""
  GRIDPANE_USER_CONFIGS_PATH=""
  report "Rocket backup: bounded SQL gzip and home USTAR WordPress content"
}
rocket_select_optional_paths() { gridpane_select_optional_paths "$@"; }
rocket_extract() { gridpane_extract "$@"; }
rocket_publish_layout() { gridpane_publish_layout; }
