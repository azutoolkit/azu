<?php

// Octane's defaults, plus the bind address: Octane's Caddyfile listens on every interface, the suite wants HOST.
return [
    'server' => 'frankenphp',
    'caddy' => [
        'env' => [
            'CADDY_GLOBAL_OPTIONS' => "auto_https disable_redirects\n\tdefault_bind ".env('HOST', '127.0.0.1'),
        ],
    ],
];
