# Recipes for Bitrix site code

Small pieces of PHP and configuration for the site itself. Each one is independent of the rest of this repository: copy the files you need into your project. The namespaces `Local\Cron` and `Local\Iblock` are placeholders, rename them as you like.

| Recipe | Problem it solves |
|---|---|
| [`phpstan`](#phpstan-that-understands-bitrix) | PHPStan reports thousands of errors on correct Bitrix code |
| [`cron-job`](#cron-jobs-that-report-a-crash) | A crashed cron job exits with 0 and looks successful |
| [`directory-property`](#directory-properties-without-a-query-per-value) | Every value of a directory property costs a database query |

Checked with the `main` module 26.800.0 and 26.1300.0, PHPStan 2.4.1 and PHP 8.3 to 8.6.

## PHPStan that understands Bitrix

Copy `bitrix.neon`, `bitrix.stub` and `bitrix-bootstrap.php` next to your PHPStan configuration and include the first one, with your document root in place of `/web/prod`. Set `$modules` at the top of `bitrix-bootstrap.php` to the directory from `scanDirectories`.

```yaml
includes:
    - bitrix.neon
parameters:
    level: 5
    paths:
        - /web/prod/local
        # PHPStan skips directories whose name starts with a dot, so name the ones you have
        - /web/prod/local/templates/.default
    scanDirectories:
        - /web/prod/bitrix/modules
```

On a production site of 751 files it brought the number of findings at level 5 from 4741 down to 777. Most of the rest came from variables that one template passes to another.

- `bitrix.stub` corrects the types that Bitrix declares too loosely. `Application::getConnection()` is documented as `Data\Connection|DB\Connection`, so PHPStan rejects `query()` and every other method of a database connection. The stub names the real type, and a misspelt method is still found.
- `bitrix-bootstrap.php` defines constants such as `SITE_ID` and the older `Bitrix\Main\Entity\*` class names, which exist only while Bitrix runs. It reads the list of names from your copy of Bitrix.
- `bitrix.neon` includes both, treats `B_PROLOG_INCLUDED` and similar constants as unknown values, and permits the variables that the framework passes to templates and components (`$arResult`, `$APPLICATION` and others). A variable that is not on the list is still reported.

For a weekly scan with an alert, see [PHPStan static analysis monitoring](../Readme.md#phpstan-static-analysis-monitoring).

## Cron jobs that report a crash

Bitrix ends an uncaught exception with `die()`, and PHP then exits with 0. Since PHP 8.4 a fatal error, such as reaching the memory limit, ends the same way. In `php job.php && touch job.ok` the crash counts as a success, and monitoring stays silent.

Call `CronJob::start()` before the Bitrix prolog and `CronJob::finish()` at the end, or `finish(1)` to report a failure of your own. When PHP shuts down before that, the guard prints a line and exits with 2. The example is in the comment of [`CronJob.php`](cron-job/CronJob.php). `php test.php` runs a job that crashes in different ways, with the guard and without it.

## Directory properties without a query per value

Bitrix resolves each new value of a directory property (a highload block) with its own query, so a catalogue page with many colours or sizes makes dozens of them whenever the component cache is empty. [`DirectoryProperty.php`](directory-property/DirectoryProperty.php) loads the whole directory once per request through the core's own method. It saves queries once a page shows more than three different values of a directory, and it leaves directories of more than 2000 rows to the core. Registration is in the comment of the class.

`benchmark.php` compares both on your site and only reads. It takes the document root, the ID of a directory property and, if you like, the number of values to show:

```
$ php benchmark.php /web/prod 1367
56 rows in the directory, 50 values shown
core                50 queries, 6.9 ms
DirectoryProperty    3 queries, 0.7 ms
the same texts
```

On a production catalogue it removed 76 queries from a listing of 20 products. When the component cache is warm, neither version makes any.
