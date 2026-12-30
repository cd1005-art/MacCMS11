<?php

declare(strict_types=1);

namespace app\web\controller;

use app\BaseController;
use app\common\exception\ApiException;
use app\common\middleware\InstallGate;
use app\common\service\AdminBootstrapService;
use think\App;
use think\facade\Db;
use think\Response;

/**
 * 二次开发（Compose 部署）：首次安装网页引导。
 *
 * 官方 v11 没有网页安装向导，首位管理员只能通过 CLI `php think admin:create` 创建。
 * Compose 部署把数据库/缓存/建表交给容器自动完成，本控制器只负责最后一步：
 * 在浏览器里设置管理员账号与口令，内部复用官方 {@see AdminBootstrapService::createSuperAdmin()}
 * （同一套唯一性校验、PasswordPolicy 强度校验与审计写入）。
 *
 * 安全约束：
 * - 仅当 admin 表为空时可访问；创建成功后写 runtime/install.lock，并引导到 /admin/；
 * - 已安装时 GET/POST /install 一律 302 到 /admin/，不再暴露表单；
 * - 提交字段在 XssInputFilter 中对 /install 精确放行，口令按原样做强度校验；
 * - 页面不引用任何静态资源、禁用索引（noindex），不依赖主题与数据库配置。
 */
final class Install extends BaseController
{
    public function __construct(App $app, private readonly AdminBootstrapService $bootstrap)
    {
        parent::__construct($app);
    }

    public function index(): Response
    {
        if ($this->adminExists()) {
            InstallGate::markInstalled();

            return redirect('/admin/');
        }

        return $this->renderForm();
    }

    public function save(): Response
    {
        if ($this->adminExists()) {
            InstallGate::markInstalled();

            return redirect('/admin/');
        }

        $name    = trim((string) $this->request->post('admin_name', ''));
        $pass    = (string) $this->request->post('admin_pass', '');
        $confirm = (string) $this->request->post('admin_pass_confirm', '');

        if (preg_match('/^[A-Za-z0-9_]{3,32}$/', $name) !== 1) {
            return $this->renderForm('管理员账号需为 3-32 位字母、数字或下划线', $name);
        }
        if ($pass !== $confirm) {
            return $this->renderForm('两次输入的管理员口令不一致', $name);
        }
        if ($pass === '') {
            return $this->renderForm('管理员口令不能为空', $name);
        }

        try {
            $this->bootstrap->createSuperAdmin($name, $pass);
        } catch (ApiException) {
            return $this->renderForm('口令强度不足：长度需 8-72 位，且同时包含字母和数字', $name);
        } catch (\InvalidArgumentException $e) {
            return $this->renderForm($e->getMessage(), $name);
        } catch (\Throwable) {
            return $this->renderForm('创建管理员失败，请查看 app 容器日志（docker compose logs app）后重试', $name);
        }

        InstallGate::markInstalled();

        return $this->renderDone($name);
    }

    private function adminExists(): bool
    {
        try {
            return (int) Db::name('admin')->count() > 0;
        } catch (\Throwable) {
            return false;
        }
    }

    private function e(string $value): string
    {
        return htmlspecialchars($value, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
    }

    private function renderForm(string $error = '', string $name = 'admin'): Response
    {
        $err = $error === '' ? '' : '<div class="alert">' . $this->e($error) . '</div>';
        $val = $this->e($name === '' ? 'admin' : $name);

        $html = <<<HTML
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<title>MacCMS 11 · 首次安装</title>
<style>
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#0f172a;color:#e2e8f0;font:15px/1.6 -apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif}
.card{width:min(440px,92vw);background:#111c33;border:1px solid #23314f;border-radius:14px;padding:28px 28px 22px;box-shadow:0 20px 50px rgba(0,0,0,.35)}
h1{margin:0 0 6px;font-size:20px}
p.sub{margin:0 0 20px;color:#94a3b8;font-size:13px}
label{display:block;margin:14px 0 6px;font-size:13px;color:#cbd5e1}
input{width:100%;box-sizing:border-box;padding:10px 12px;border-radius:8px;border:1px solid #334155;background:#0b1426;color:#e2e8f0;font-size:15px;outline:none}
input:focus{border-color:#38bdf8}
button{margin-top:22px;width:100%;padding:11px 14px;border:0;border-radius:8px;background:#0ea5e9;color:#fff;font-size:15px;font-weight:600;cursor:pointer}
button:hover{background:#0284c7}
.alert{margin:0 0 14px;padding:10px 12px;border-radius:8px;background:#3b1219;border:1px solid #7f1d1d;color:#fecaca;font-size:13px}
.hint{margin-top:16px;color:#64748b;font-size:12px}
a{color:#38bdf8}
</style>
</head>
<body>
<div class="card">
  <h1>MacCMS 11 首次安装</h1>
  <p class="sub">数据库与缓存已由 Docker Compose 初始化完成，只需创建后台管理员账号。</p>
  {$err}
  <form method="post" action="/install" autocomplete="off">
    <label for="admin_name">管理员账号</label>
    <input id="admin_name" name="admin_name" value="{$val}" maxlength="32" required>
    <label for="admin_pass">管理员口令（8-72 位，需同时包含字母和数字）</label>
    <input id="admin_pass" name="admin_pass" type="password" maxlength="72" required>
    <label for="admin_pass_confirm">确认管理员口令</label>
    <input id="admin_pass_confirm" name="admin_pass_confirm" type="password" maxlength="72" required>
    <button type="submit">完成安装</button>
  </form>
  <p class="hint">安装完成后本页面自动失效，管理员登录入口为 <a href="/admin/">/admin/</a>。</p>
</div>
</body>
</html>
HTML;

        return Response::create($html, 'html')->header(['Cache-Control' => 'no-store']);
    }

    private function renderDone(string $name): Response
    {
        $val = $this->e($name);

        $html = <<<HTML
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<title>MacCMS 11 · 安装完成</title>
<style>
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#0f172a;color:#e2e8f0;font:15px/1.7 -apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif}
.card{width:min(440px,92vw);background:#111c33;border:1px solid #23314f;border-radius:14px;padding:28px;text-align:center}
h1{margin:0 0 10px;font-size:20px;color:#86efac}
p{margin:6px 0;color:#cbd5e1}
a.btn{display:inline-block;margin-top:18px;padding:10px 22px;border-radius:8px;background:#0ea5e9;color:#fff;text-decoration:none;font-weight:600}
</style>
</head>
<body>
<div class="card">
  <h1>安装完成</h1>
  <p>后台管理员账号 <strong>{$val}</strong> 已创建。</p>
  <p>访问 <a href="/admin/">/admin/</a> 登录后台，登录后请妥善保管账号信息。</p>
  <a class="btn" href="/admin/">进入后台</a>
</div>
</body>
</html>
HTML;

        return Response::create($html, 'html')->header(['Cache-Control' => 'no-store']);
    }
}
