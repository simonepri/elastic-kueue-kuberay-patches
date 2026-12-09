# Add the archive tools used by Bazel's bootstrap to Ray's manylinux base image.
ARG BASE_IMAGE
FROM ${BASE_IMAGE}
RUN yum -y install zip unzip && yum clean all
