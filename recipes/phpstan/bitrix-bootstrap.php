<?php

/**
 * What exists only while Bitrix runs: its constants, and the older D7 names of the ORM classes. PHPStan executes this
 * file before the analysis (bootstrapFiles in bitrix.neon).
 */

// The modules of the site you analyse, the directory from scanDirectories.
$modules = '/web/prod/bitrix/modules';

define('SITE_ID', 's1');
define('SITE_DIR', '/');
define('SITE_TEMPLATE_ID', 'main');
define('SITE_TEMPLATE_PATH', '/local/templates/main');
define('LANGUAGE_ID', 'ru');
define('POST_FORM_ACTION_URI', '/');

// Bitrix\Main\Entity\Event and the like are aliases of Bitrix\Main\ORM classes. The list comes from Bitrix itself.
$list = $modules . '/main/include/compatibility.php';
$source = is_file($list) ? (string)file_get_contents($list) : '';
preg_match_all("/'(Bitrix\\\\[\\w\\\\]+)'\\s*=>\\s*'(Bitrix\\\\[\\w\\\\]+)'/", $source, $found);
if ($found[1] === []) {
    throw new RuntimeException("No class aliases in {$list}: set \$modules in " . __FILE__);
}
// Bitrix ignores the case of an alias, and its own list has Entity\DatetimeField.
$aliases = array_combine(array_map('strtolower', $found[1]), $found[2]);

spl_autoload_register(static function (string $class) use ($modules, $aliases): void {
    static $loading = false;
    $target = $aliases[strtolower($class)] ?? null;
    if ($target !== null) {
        $loading = true;
        if (class_exists($target) || interface_exists($target)) {
            class_alias($target, $class);
        }
        $loading = false;
        return;
    }
    // An alias needs its class loaded, with the parents. Every other class PHPStan reads without executing it.
    if ($loading && str_starts_with($class, 'Bitrix\\Main\\')) {
        $path = str_replace('\\', '/', substr($class, strlen('Bitrix\\Main\\'))) . '.php';
        // Older versions of Bitrix have these paths in lower case.
        foreach ([$path, strtolower($path)] as $name) {
            if (is_file("{$modules}/main/lib/{$name}")) {
                require_once "{$modules}/main/lib/{$name}";
                return;
            }
        }
    }
});
