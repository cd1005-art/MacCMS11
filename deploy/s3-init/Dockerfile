# 对象存储初始化镜像：复用官方 docker/s3-init.py，构建阶段装好 minio SDK，运行一次即退出。
FROM python:3.12-slim
ARG PIP_INDEX_URL=https://mirrors.aliyun.com/pypi/simple/
ARG PIP_TRUSTED_HOST=mirrors.aliyun.com
RUN if [ -n "$PIP_INDEX_URL" ]; then \
      pip install --no-cache-dir --disable-pip-version-check -i "$PIP_INDEX_URL" --trusted-host "$PIP_TRUSTED_HOST" 'minio==7.2.20'; \
    else \
      pip install --no-cache-dir --disable-pip-version-check 'minio==7.2.20'; \
    fi
COPY docker/s3-init.py /s3-init.py
CMD ["python", "/s3-init.py"]
