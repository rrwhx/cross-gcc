"""基础解释器和虚拟环境共用随包证书，保留用户指定的证书文件。"""
import os
import sys

os.environ.setdefault("SSL_CERT_FILE", os.path.join(sys.base_prefix, "share/ca-certificates/cacert.pem"))
