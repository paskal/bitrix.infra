<?php

namespace Local\Cron;

/**
 * Exit code of a scheduled job: 0 only when the job itself says that it has finished.
 *
 * Bitrix ends an uncaught exception with die(), and PHP then exits with 0; since PHP 8.4 a fatal error ends the same
 * way. A crontab line such as «php job.php && touch /tmp/job.ok», or a parent script that checks the exit code, takes
 * the crash for a success.
 *
 * Call start() before the Bitrix prolog and leave the job through finish(), or finish(1) to report a failure of your
 * own. When PHP shuts down before that, the guard prints a line and exits with 2, a die() deep inside a module included:
 *
 *     require __DIR__ . '/CronJob.php';
 *     \Local\Cron\CronJob::start();
 *     $_SERVER['DOCUMENT_ROOT'] = '/web/prod';
 *     require $_SERVER['DOCUMENT_ROOT'] . '/bitrix/modules/main/include/prolog_before.php';
 *     // the work
 *     \Local\Cron\CronJob::finish();
 */
final class CronJob
{
    private const FATAL = E_ERROR | E_PARSE | E_CORE_ERROR | E_COMPILE_ERROR | E_USER_ERROR | E_RECOVERABLE_ERROR;

    private static bool $finished = false;

    public static function start(): void
    {
        // Shutdown functions run in the order of registration, and die() in the one of Bitrix would skip the rest.
        register_shutdown_function(static function (): void {
            if (self::$finished) {
                return;
            }
            self::logFatalError();
            echo date('Y-m-d H:i:s'), " FAILED the job did not reach its end\n";
            exit(2);
        });
    }

    public static function finish(int $code = 0): never
    {
        self::$finished = true;
        exit($code);
    }

    /** Bitrix has logged an exception by now, but not a fatal error: its own shutdown function will not run. */
    private static function logFatalError(): void
    {
        $error = error_get_last();
        if ($error === null || !($error['type'] & self::FATAL)) {
            return;
        }
        // The error may be the memory limit itself.
        ini_set('memory_limit', '-1');
        echo date('Y-m-d H:i:s'), ' FATAL ', $error['message'], ' in ', $error['file'], ':', $error['line'], "\n";
        if (class_exists(\Bitrix\Main\Application::class, false) && \Bitrix\Main\Application::hasInstance()) {
            \Bitrix\Main\Application::getInstance()->getExceptionHandler()->writeToLog(
                new \ErrorException($error['message'], 0, $error['type'], $error['file'], $error['line']),
                \Bitrix\Main\Diag\ExceptionHandlerLog::FATAL
            );
        }
    }
}
