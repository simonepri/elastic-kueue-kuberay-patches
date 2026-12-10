# Add the archive tools used by Bazel's bootstrap to Ray's manylinux base image.
ARG BASE_IMAGE
FROM ${BASE_IMAGE}
RUN yum -y install zip unzip && yum clean all && \
    ln -sf /opt/python/cp310-cp310/bin/python3 /usr/local/bin/python3
