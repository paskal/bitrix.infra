<?php

declare(strict_types=1);

/**
 * Runs a job that ends in different ways and checks its exit code. A stub stands in for Bitrix and ends every crash the
 * way Bitrix does, with die() from its exception handler and from its shutdown function. Usage: php test.php
 */

const BITRIX = <<<'PHP'
<?php
namespace Bitrix\Main\Diag { class ExceptionHandlerLog { const FATAL = 5; } }
namespace Bitrix\Main {
class Handler
{
    public function writeToLog(\Throwable $error, int $type): void { echo "LOGGED {$type}: ", $error->getMessage(), "\n"; }
    public function handleFatalError(): void { if (error_get_last()) { echo "BITRIX DIED\n"; die(); } }
}
class Application
{
    private static ?self $instance = null;
    public Handler $handler;
    public static function start(): void { self::$instance = new self(); self::$instance->handler = new Handler(); }
    public static function hasInstance(): bool { return self::$instance !== null; }
    public static function getInstance(): self { return self::$instance; }
    public function getExceptionHandler(): Handler { return $this->handler; }
}
if (getenv('SCENARIO') === 'dies in the prolog') { die(); }
Application::start();
set_exception_handler(static function (\Throwable $error): void { Application::getInstance()->getExceptionHandler()->writeToLog($error, 1); die(); });
register_shutdown_function([Application::getInstance()->getExceptionHandler(), 'handleFatalError']);
}
PHP;

const JOB = <<<'PHP'
<?php
ini_set('display_errors', '0');
if (getenv('GUARD') !== 'off') { require __DIR__ . '/CronJob.php'; \Local\Cron\CronJob::start(); }
require __DIR__ . '/prolog.php';
switch (getenv('SCENARIO')) {
    case 'throws': throw new \RuntimeException('server has gone away');
    case 'runs out of memory': ini_set('memory_limit', '8M'); $fill = []; while (true) { $fill[] = str_repeat('x', 100000); }
    case 'vendor code dies': die();
    case 'reaches the last line without finish': return;
    case 'finds a problem': \Local\Cron\CronJob::finish(1);
}
if (getenv('GUARD') !== 'off') { \Local\Cron\CronJob::finish(); }
PHP;

$folder = sys_get_temp_dir() . '/cron-job-' . getmypid();
mkdir($folder, 0700);
copy(__DIR__ . '/CronJob.php', $folder . '/CronJob.php');
file_put_contents($folder . '/prolog.php', BITRIX);
file_put_contents($folder . '/job.php', JOB);

$failed = 0;
$check = static function (string $scenario, int $code, string $text = '', string $guard = 'on') use ($folder, &$failed): void {
    $process = proc_open([PHP_BINARY, $folder . '/job.php'], [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, null, ['SCENARIO' => $scenario, 'GUARD' => $guard]);
    if (!is_resource($process)) { throw new \RuntimeException('php did not start'); }
    $output = (string)stream_get_contents($pipes[1]) . (string)stream_get_contents($pipes[2]);
    $got = proc_close($process);
    if ($got === $code && ($text === '' || str_contains($output, $text))) { return; }
    $failed++;
    echo "FAIL {$scenario} (guard {$guard}): exit {$got}, expected {$code} with «{$text}»; got: ", mb_substr(trim($output), 0, 300), "\n";
};
$check('healthy', 0);
$check('finds a problem', 1);
$check('throws', 2, 'LOGGED 1: server has gone away');
$check('runs out of memory', 2, 'LOGGED 5: Allowed memory size');
$check('dies in the prolog', 2, 'did not reach its end');
$check('vendor code dies', 2, 'did not reach its end');
$check('reaches the last line without finish', 2, 'did not reach its end');
// The defect itself: without the guard the same crashes end with 0, a fatal error since PHP 8.4 only.
$check('throws', 0, 'LOGGED 1', 'off');
$check('runs out of memory', PHP_VERSION_ID >= 80400 ? 0 : 255, 'BITRIX DIED', 'off');
foreach (['CronJob.php', 'prolog.php', 'job.php'] as $file) { unlink($folder . '/' . $file); }
rmdir($folder);

echo $failed === 0 ? "all passed\n" : "{$failed} failed\n";
exit($failed === 0 ? 0 : 1);
