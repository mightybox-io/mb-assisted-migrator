<?php

// Executed by WP-CLI. Avoid WP_Query's complete result and object caches.
global $wpdb;
$last = 0;
$count = 0;
do {
    $rows = $wpdb->get_results($wpdb->prepare(
        "SELECT ID,post_type,post_status,post_name,post_title,post_content,post_excerpt,post_parent,menu_order FROM {$wpdb->posts} WHERE ID > %d AND post_type IN ('post','page') AND post_status IN ('publish','future','draft','pending','private','trash','auto-draft','inherit') ORDER BY ID ASC LIMIT 200",
        $last
    ), ARRAY_A);
    if ($wpdb->last_error !== '' || ! is_array($rows)) {
        throw new RuntimeException('Content batch could not be read');
    }
    foreach ($rows as $row) {
        $id = (int) $row['ID'];
        if ($id <= $last || ++$count > 100000) {
            throw new RuntimeException('Content inventory exceeded its bounds');
        }
        echo json_encode($row, JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES), "\n";
        $last = $id;
    }
    $batchCount = count($rows);
    unset($rows);
    $wpdb->flush();
} while ($batchCount === 200);
