<?php

declare(strict_types=1);

namespace app\common\middleware;

use app\Request;
use Closure;
use think\facade\Db;
use think\Response;

/**
 * 二次开发（Compose 部署）：首次安装门卫。
 *
 * 官方 v11 只提供 CLI `admin:create` 建首位管理员，没有网页安装向导。本中间件在
 * 「尚未安装」时把前台请求导向 /install：
 * - 已安装判定：runtime/install.lock 存在（快路径，每请求一次 is_file，不查库）；
 *   锁不存在时查 admin 表，有记录则补写锁文件并放行（兼容 INSTALL_MODE=auto 由容器直接建号）。
 * - 排除 /install 本身，避免死循环；/healthz 在全局中间件更外层短路，不受影响。
 */
final class InstallGate
{
    public const LOCK_FILE = 'install.lock';

    public function handle(Request $request, Closure $next): Response
    {
        if (self::isInstalled()) {
            return $next($request);
        }

        if (trim((string) $request->pathinfo(), '/') === 'install') {
            return $next($request);
        }

        if ($request->isGet() || $request->isHead()) {
            return redirect('/install');
        }

        return json(['status' => 'error', 'message' => '系统尚未完成初始化，请先在浏览器访问 /install'], 503);
    }

    /**
     * 是否已安装：锁文件快路径 + admin 表兜底（未建表等异常按未安装处理，交给 /install 提示）。
     */
    public static function isInstalled(): bool
    {
        $lock = self::lockPath();
        if (is_file($lock)) {
            return true;
        }

        try {
            if ((int) Db::name('admin')->count() > 0) {
                self::markInstalled();
                return true;
            }
        } catch (\Throwable) {
            return false;
        }

        return false;
    }

    public static function lockPath(): string
    {
        return rtrim(app()->getRootPath(), '/\\') . DIRECTORY_SEPARATOR . 'runtime' . DIRECTORY_SEPARATOR . self::LOCK_FILE;
    }

    public static function markInstalled(): void
    {
        $lock = self::lockPath();
        $dir  = dirname($lock);
        if (!is_dir($dir)) {
            @mkdir($dir, 0755, true);
        }
        @file_put_contents($lock, date('c') . "\n");
    }
}
