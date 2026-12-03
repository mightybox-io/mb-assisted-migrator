#!/usr/bin/env bash
kinsta_detect() {
  grep -Eq '^database-kinsta/site\.sql$' "$1" &&
    grep -Eq '^htdocs/wp-content/(plugins|themes|uploads)/' "$1"
}
kinsta_load_layout() {
  gridpane_load_layout "$1"
  GRIDPANE_DB_DIR="database-kinsta"
  GRIDPANE_WP_CONFIG_PATH=""
  GRIDPANE_USER_CONFIGS_PATH=""
  report "Kinsta backup: root SQL export and public/wp-content"
}
kinsta_select_optional_paths() { gridpane_select_optional_paths "$@"; }
kinsta_extract() { gridpane_extract "$@"; }
kinsta_publish_layout() { gridpane_publish_layout; }
