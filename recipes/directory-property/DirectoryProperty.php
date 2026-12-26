<?php

namespace Local\Iblock;

use Bitrix\Highloadblock\HighloadBlockTable;
use Bitrix\Main\Loader;

/**
 * The «directory» iblock property (values from a highload block) that loads a directory whole, with two queries, in
 * place of one query per value. It saves queries once a page shows more than three different values of a directory.
 *
 * CIBlockPropertyDirectory::GetExtendedValue() looks up every value it has not seen yet with its own query, but given a
 * list of values it loads them all with one and keeps them until the end of the request. So before the first value of
 * a directory is resolved, this class passes the core the list of all its UF_XML_ID. Everything else stays with the core.
 *
 * Register it in php_interface/init.php; for one property type Bitrix uses the last handler, hence the sort of 1000:
 *
 *     require_once __DIR__ . '/include/DirectoryProperty.php';
 *     \Bitrix\Main\EventManager::getInstance()->addEventHandlerCompatible('iblock', 'OnIBlockPropertyBuildList',
 *         [\Local\Iblock\DirectoryProperty::class, 'getUserTypeDescription'], false, 1000);
 */
final class DirectoryProperty
{
    /** Loading a larger directory whole can cost more than the queries it saves; the core resolves its values one by one. */
    private const MAX_ROWS = 2000;

    /** @var array<string, true> */
    private static array $loaded = [];

    public static function getUserTypeDescription(): array
    {
        if (!Loader::includeModule('highloadblock')) {
            return [];
        }
        $description = \CIBlockPropertyDirectory::GetUserTypeDescription();
        $description['GetPublicViewHTML'] = [self::class, 'getPublicViewHtml'];
        $description['GetExtendedValue'] = [self::class, 'getExtendedValue'];
        return $description;
    }

    /** Text of a value on a page: CIBlockFormatProperties::GetDisplayValue(). */
    public static function getPublicViewHtml($property, $value, $control): string
    {
        self::load($property, $value);
        return \CIBlockPropertyDirectory::GetPublicViewHTML($property, $value, $control);
    }

    /** Value with its picture: the smart filter and the offer pickers of catalogue components. */
    public static function getExtendedValue($property, $value)
    {
        self::load($property, $value);
        return \CIBlockPropertyDirectory::GetExtendedValue($property, $value);
    }

    private static function load($property, $value): void
    {
        $table = (string)($property['USER_TYPE_SETTINGS']['TABLE_NAME'] ?? '');
        // The core resolves a list of values with one query by itself.
        if ($table === '' || isset(self::$loaded[$table]) || is_array($value['VALUE'] ?? null)) {
            return;
        }
        self::$loaded[$table] = true;
        $block = HighloadBlockTable::getRow(['filter' => ['=TABLE_NAME' => $table], 'cache' => ['ttl' => 86400]]);
        if ($block === null) {
            return;
        }
        $entity = HighloadBlockTable::compileEntity($block);
        if (!$entity->hasField('UF_XML_ID')) {
            return;
        }
        $rows = $entity->getDataClass()::getList(['select' => ['UF_XML_ID'], 'limit' => self::MAX_ROWS + 1])->fetchAll();
        $ids = array_filter(array_column($rows, 'UF_XML_ID'), static fn($id): bool => (string)$id !== '');
        if ($ids !== [] && count($rows) <= self::MAX_ROWS) {
            \CIBlockPropertyDirectory::GetExtendedValue($property, ['VALUE' => array_values($ids)]);
        }
    }
}
