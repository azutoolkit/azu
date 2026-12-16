<?php

// The skeleton's `database` session driver would write to the benchmark database, so sessions live in the
// (encrypted) session cookie instead. Everything else is the framework's default.
return [
    'driver' => 'cookie',
];
