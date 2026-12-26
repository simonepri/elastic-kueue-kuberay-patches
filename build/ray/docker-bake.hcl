// Connect Ray's pinned upstream Dockerfiles to the Ubuntu base, wheel, and local patch overlay.
variable "RAY_OS_IMAGE" {
  default = ""
}

variable "RAY_UPSTREAM" {
  default = ""
}

variable "RAY_UPSTREAM_COMMIT" {
  default = ""
}

variable "RAY_VARIANT" {
  default = ""
}

variable "RAY_LOCAL_VERSION" {
  default = ""
}

variable "RAY_WHEEL_BASE_URL" {
  default = ""
}

variable "RAY_PYTHON_VERSION" {
  default = "3.13"
}

variable "RAY_PYTHON_TAG" {
  default = "cp313"
}

variable "RAY_IMAGE_TAGS" {
  default = ""
}

variable "RAY_PLATFORMS" {
  default = ""
}

target "_platforms" {
  platforms = RAY_PLATFORMS == "" ? [] : split(",", RAY_PLATFORMS)
}

target "_local-dockerfile" {
  inherits   = ["_platforms"]
  context    = "third_party/ray"
  dockerfile = "../../build/ray/Dockerfile"
  args = {
    RAY_OS_IMAGE = RAY_OS_IMAGE
  }
}

target "os" {
  inherits = ["_local-dockerfile"]
  target   = "os"
}

target "base-deps" {
  inherits   = ["_platforms"]
  context    = "third_party/ray"
  dockerfile = "docker/base-deps/Dockerfile"
  contexts = {
    ray-os = "target:os"
  }
  args = {
    BUILDKIT_SYNTAX = "docker/dockerfile:1"
    BASE_IMAGE      = "ray-os"
    PYTHON_VERSION  = RAY_PYTHON_VERSION
  }
}

target "wheel" {
  inherits = ["_local-dockerfile"]
  target   = "upstream-wheel"
  contexts = {
    ray-base = "target:base-deps"
  }
  args = {
    RAY_UPSTREAM       = RAY_UPSTREAM
    RAY_LOCAL_VERSION  = RAY_LOCAL_VERSION
    RAY_WHEEL_BASE_URL = RAY_WHEEL_BASE_URL
    RAY_PYTHON_TAG     = RAY_PYTHON_TAG
  }
}

target "runtime" {
  inherits   = ["_platforms"]
  context    = "third_party/ray"
  dockerfile = "ci/docker/ray-image.Dockerfile"
  contexts = {
    ray-base     = "target:base-deps"
    patched-wheel = "target:wheel"
  }
  args = {
    BUILDKIT_SYNTAX = "docker/dockerfile:1"
    BASE_IMAGE      = "ray-base"
    RAY_WHEEL_IMAGE = "patched-wheel"
    PLATFORM        = RAY_VARIANT == "" ? "cpu" : trimprefix(RAY_VARIANT, "-")
    PYTHON_VERSION  = RAY_PYTHON_VERSION
    RAY_COMMIT      = RAY_UPSTREAM_COMMIT
    RAY_VERSION     = RAY_UPSTREAM
  }
}

target "image" {
  inherits = ["_local-dockerfile"]
  target   = "image"
  tags     = split(",", RAY_IMAGE_TAGS)
  contexts = {
    ray-runtime = "target:runtime"
  }
  args = {
    RAY_LOCAL_VERSION = RAY_LOCAL_VERSION
  }
}
