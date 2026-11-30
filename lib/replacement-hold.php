<?php
/** Plugin Name: MB Migrator Replacement Hold */
if (!defined('ABSPATH')) exit;
// Keep HTTP requests out while the destination snapshot or restore is changing.
// CLI operations are the migration worker's separately authenticated channel.
if (!defined('WP_CLI') || !WP_CLI) {
    http_response_code(503);
    header('Retry-After: 300');
    header('Cache-Control: no-store');
    exit('This site is temporarily unavailable while its migration is being prepared.');
}
