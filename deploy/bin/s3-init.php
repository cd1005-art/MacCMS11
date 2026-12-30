<?php
/**
 * 对象存储初始化（幂等），由 app 容器启动脚本在启动 FrankenPHP 前调用。
 *
 * - 建 bucket（默认 cmsai）；
 * - 设置匿名只读 bucket 策略：只放行 s3:GetObject，不给 ListBucket（/storage 由 Caddy 只读反代到 RustFS，不带签名）；
 * - 应用自身直接用 RustFS 根凭据（RUSTFS_ROOT_KEY / RUSTFS_ROOT_SECRET）读写对象。
 *
 * 环境变量：FILESYSTEM_S3_ENDPOINT、FILESYSTEM_S3_BUCKET、FILESYSTEM_S3_REGION、
 * FILESYSTEM_S3_KEY、FILESYSTEM_S3_SECRET。
 */
require '/srv/cmsai/vendor/autoload.php';

use Aws\Exception\AwsException;
use Aws\S3\S3Client;

$bucket = getenv('FILESYSTEM_S3_BUCKET') ?: 'cmsai';
$region = getenv('FILESYSTEM_S3_REGION') ?: 'us-east-1';

$client = new S3Client([
    'version' => 'latest',
    'region' => $region,
    'endpoint' => getenv('FILESYSTEM_S3_ENDPOINT') ?: 'http://rustfs:9000',
    'use_path_style_endpoint' => true,
    'credentials' => [
        'key' => getenv('FILESYSTEM_S3_KEY') ?: '',
        'secret' => getenv('FILESYSTEM_S3_SECRET') ?: '',
    ],
]);

try {
    $client->headBucket(['Bucket' => $bucket]);
    echo "[s3-init] bucket 已存在：{$bucket}\n";
} catch (AwsException $e) {
    if ((int) $e->getStatusCode() !== 404) {
        fwrite(STDERR, "[s3-init] 查询 bucket 失败：" . $e->getAwsErrorMessage() . "\n");
        exit(1);
    }
    try {
        $client->createBucket(['Bucket' => $bucket]);
        echo "[s3-init] 已创建 bucket：{$bucket}\n";
    } catch (AwsException $e) {
        fwrite(STDERR, "[s3-init] 创建 bucket 失败：" . $e->getAwsErrorMessage() . "\n");
        exit(1);
    }
}

$policy = json_encode([
    'Version' => '2012-10-17',
    'Statement' => [[
        'Effect' => 'Allow',
        'Principal' => ['AWS' => ['*']],
        'Action' => ['s3:GetObject'],
        'Resource' => ['arn:aws:s3:::' . $bucket . '/*'],
    ]],
], JSON_UNESCAPED_SLASHES);

try {
    $client->putBucketPolicy(['Bucket' => $bucket, 'Policy' => $policy]);
    echo "[s3-init] 匿名只读策略：已设置（只允许读取对象，不允许列目录）\n";
} catch (AwsException $e) {
    fwrite(STDERR, "[s3-init] 设置匿名只读策略失败：" . $e->getAwsErrorMessage() . "\n");
    exit(1);
}
