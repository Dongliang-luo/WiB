# syntax=docker/dockerfile:1
FROM ubuntu:22.04 AS base

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install --no-install-recommends -y \
    build-essential \
    gcc-11 \
    g++-11 \
    m4 \
    curl \
    wget \
    vim \
    openssh-client \
    python3 \
    python3-dev \
    python3-pip \
    protobuf-compiler \
    libprotobuf-dev \
    libpng-dev \
    libhdf5-dev \
    libgoogle-perftools-dev \
    ca-certificates \
    git; git config --global url."https://github.com/".insteadOf git://github.com/

# Get newer scons (4.11) for compiledb
RUN pip3 install scons

# Set the working directory inside the container
WORKDIR /work
RUN git config --global --add safe.directory /work

COPY ./util/ece565/setup_glibc231.sh /usr/local/bin/setup_glibc231.sh
RUN chmod +x /usr/local/bin/setup_glibc231.sh
RUN /usr/local/bin/setup_glibc231.sh

RUN mkdir -p /package/gcc
RUN wget -P /package/gcc https://gfortran.meteodat.ch/download/x86_64/releases/gcc-4.9.4.tar.xz https://gfortran.meteodat.ch/download/x86_64/releases/gcc-8.3.0.tar.xz
RUN tar -xf /package/gcc/gcc-4.9.4.tar.xz -C /package/gcc && mv /package/gcc/gcc-4.9.4 /package/gcc/4.9.4
RUN tar -xf /package/gcc/gcc-8.3.0.tar.xz -C /package/gcc && mv /package/gcc/gcc-8.3.0 /package/gcc/8.3.0

# Keep the container alive for active terminal development
CMD ["sleep", "infinity"]
