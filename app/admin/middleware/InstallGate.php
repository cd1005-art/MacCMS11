<?php

declare(strict_types=1);

namespace app\admin\middleware;

use app\common\middleware\InstallGate as CommonInstallGate;
use app\Request;
use Closure;
use think\Response;

/**
 * 二次开发（Compose 部署）：后台应用侧的首次安装门卫。
 *
 * 未安装时访问 `/admin/`（后台界面入口）重定向到 `/install`，其余后台接口返回 503 JSON，
 * 避免出现「后台登录页能打开但库里没有管理员、永远登录不上」的状态。
 */
final class InstallGate
{
    public function handle(Request $request, Closure $next): Response
    {
        if (CommonInstallGate::isInstalled()) {
            return $next($request);
        }

        if ($request->isGet() || $request->isHead()) {
            return redirect('/install');
        }

        return json(['status' => 'error', 'message' => '系统尚未完成初始化，请先在浏览器访问 /install'], 503);
    }
}
