#!/usr/bin/env bash

normalization_profile_validate() {
  case "$1" in
    none|wp-engine-v1|kinsta-v1|rocket-net-v1|xcloud-v1|gridpane-v1) return 0 ;;
  esac
  return 1
}

normalization_profile_rules() {
  case "$1" in
    none) return 0 ;;
    wp-engine-v1)
      cat <<'EOF'
wpengine.mu.wpengine-common-v1|mu-plugins/wpengine-common
wpengine.mu.force-strong-passwords-v1|mu-plugins/force-strong-passwords
wpengine.mu.loader-v1|mu-plugins/mu-plugin.php
wpengine.mu.slt-force-strong-passwords-v1|mu-plugins/slt-force-strong-passwords.php
wpengine.mu.stop-long-comments-v1|mu-plugins/stop-long-comments.php
wpengine.mu.seamless-login-loader-v1|mu-plugins/wpe-wp-sign-on-plugin.php
wpengine.mu.seamless-login-v1|mu-plugins/wpe-wp-sign-on-plugin
wpengine.mu.cache-loader-v1|mu-plugins/wpe-cache-plugin.php
wpengine.mu.cache-plugin-v1|mu-plugins/wpe-cache-plugin
wpengine.mu.update-source-loader-v1|mu-plugins/wpe-update-source-selector.php
wpengine.mu.update-source-selector-v1|mu-plugins/wpe-update-source-selector
wpengine.mu.security-auditor-v1|mu-plugins/wpengine-security-auditor.php
EOF
      ;;
    kinsta-v1)
      cat <<'EOF'
kinsta.mu.loader-v1|mu-plugins/kinsta-mu-plugins.php
kinsta.mu.platform-v1|mu-plugins/kinsta-mu-plugins
EOF
      ;;
    gridpane-v1)
      cat <<'EOF'
gridpane.mu.mailer-loader-v1|mu-plugins/mu-gridpane-mailer.php
gridpane.mu.mailer-v1|mu-plugins/gridpane-mailer
gridpane.mu.cli-login-v1|mu-plugins/wp-cli-login-server.php
EOF
      ;;
    xcloud-v1)
      cat <<'EOF'
xcloud.mu.auto-login-v1|mu-plugins/xcloud-auto-login.php
EOF
      ;;
    rocket-net-v1)
      cat <<'EOF'
rocket.mu.loader-v1|mu-plugins/cdn-cache-management.php
rocket.mu.platform-v1|mu-plugins/cdn-cache-management
EOF
      ;;
    *) return 1 ;;
  esac
}

normalization_profile_remote_args() {
  local profile="$1" rule_id relative_path
  printf '%s\n' "$profile"
  while IFS='|' read -r rule_id relative_path; do
    [[ -n "$rule_id" ]] || continue
    printf '%s|%s\n' "$rule_id" "$relative_path"
  done < <(normalization_profile_rules "$profile")
}

normalization_profile_rsync_excludes() {
  local profile="$1" rule_id relative_path
  while IFS='|' read -r rule_id relative_path; do
    [[ -n "$rule_id" ]] || continue
    printf '/%s\n/%s/***\n' "$relative_path" "$relative_path"
  done < <(normalization_profile_rules "$profile")
}

normalization_profile_has_rule() {
  local profile="$1" expected="$2" rule_id relative_path
  while IFS='|' read -r rule_id relative_path; do
    [[ "$rule_id" == "$expected" ]] && return 0
  done < <(normalization_profile_rules "$profile")
  return 1
}
