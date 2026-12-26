<?php

/**
 * Queries and time to show the values of a directory property, with the core class and with DirectoryProperty.
 * Reads only. Usage: php benchmark.php <document root> <property id> [values, 50 by default]
 */

use Bitrix\Highloadblock\HighloadBlockTable;
use Bitrix\Main\Application;
use Bitrix\Main\Loader;
use Local\Iblock\DirectoryProperty;

$stop = static function (string $reason): never {
    fwrite(STDERR, $reason . "\n");
    exit(2);
};
$limit = (int)($argv[3] ?? 50);
if ($argc < 3 || $limit < 1) {
    $stop('usage: php benchmark.php <document root> <property id> [values]');
}
$_SERVER['DOCUMENT_ROOT'] = rtrim($argv[1], '/');
define('NO_KEEP_STATISTIC', true);
define('NOT_CHECK_PERMISSIONS', true);
// Otherwise the prolog runs the agents that are due.
define('NO_AGENT_CHECK', true);
define('BX_NO_ACCELERATOR_RESET', true);
require $_SERVER['DOCUMENT_ROOT'] . '/bitrix/modules/main/include/prolog_before.php';
while (ob_get_level()) {
    ob_end_clean();
}
// A site that has registered the class has loaded its own copy by now.
if (!class_exists(DirectoryProperty::class)) {
    require __DIR__ . '/DirectoryProperty.php';
}
Loader::requireModule('iblock');
Loader::requireModule('highloadblock');

$property = \CIBlockProperty::GetByID((int)$argv[2])->Fetch();
if (!$property || $property['USER_TYPE'] !== 'directory') {
    $stop("{$argv[2]} is not a directory property");
}
$block = HighloadBlockTable::getRow(['filter' => ['=TABLE_NAME' => $property['USER_TYPE_SETTINGS']['TABLE_NAME'] ?? '']]);
$entity = $block === null ? null : HighloadBlockTable::compileEntity($block);
if ($entity === null || !$entity->hasField('UF_XML_ID')) {
    $stop("property {$argv[2]} has no highload block with UF_XML_ID");
}
$rows = $entity->getDataClass()::getList(['select' => ['UF_XML_ID']])->fetchAll();
$values = array_slice(array_column($rows, 'UF_XML_ID'), 0, $limit);
if ($values === []) {
    $stop('the directory is empty');
}
echo count($rows), ' rows in the directory, ', count($values), " values shown\n";

$shown = [];
foreach (['core' => [\CIBlockPropertyDirectory::class, 'GetPublicViewHTML'], 'DirectoryProperty' => [DirectoryProperty::class, 'getPublicViewHtml']] as $name => $show) {
    \CIBlockPropertyDirectory::cleanCache();
    $tracker = Application::getConnection()->startTracker(true);
    $start = hrtime(true);
    foreach ($values as $value) {
        $shown[$name][] = $show($property, ['VALUE' => $value], []);
    }
    printf("%-18s %3d queries, %.1f ms\n", $name, count($tracker->getQueries()), (hrtime(true) - $start) / 1e6);
    Application::getConnection()->stopTracker();
}
echo $shown['core'] === $shown['DirectoryProperty'] ? "the same texts\n" : "THE TEXTS DIFFER\n";
exit($shown['core'] === $shown['DirectoryProperty'] ? 0 : 1);
