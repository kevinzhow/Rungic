# SPAKE2 for wireless-debugging pairing from BoringSSL (the SPAKE2 adbd itself uses, via the prefab
# package io.github.vvb2060.ndk:boringssl, as Shizuku does), behind the API libadb-android calls
# (Spake2Context.kt). Replaces spake2-android (LGPL-3.0).
cmake_minimum_required(VERSION 3.22.1)
project(rungic_spake2 C)
find_package(boringssl REQUIRED CONFIG)
add_library(rungic_spake2 SHARED spake2_jni.c)
target_link_libraries(rungic_spake2 boringssl::crypto_static)
