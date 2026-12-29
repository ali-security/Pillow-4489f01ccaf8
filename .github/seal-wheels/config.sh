# Define custom utilities
# Test for OS X with [ -n "$IS_OSX" ]

ARCHIVE_SDIR=pillow-depends-master

# Package versions for fresh source builds
FREETYPE_VERSION=2.10.2
LIBPNG_VERSION=1.6.37
ZLIB_VERSION=1.2.11
JPEG_VERSION=9d
OPENJPEG_VERSION=2.3.1
XZ_VERSION=5.2.5
TIFF_VERSION=4.1.0
LCMS2_VERSION=2.11
GIFLIB_VERSION=5.1.4
LIBWEBP_VERSION=1.1.0
BZIP2_VERSION=1.0.8
LIBXCB_VERSION=1.14

# Seal: pillow-wheels@7.2.0 config.sh, built on the fork's GitHub runners.
# Linux: pin patchelf 0.10 (zeroing removed) + auditwheel 3.1.1, the release-era
# repair tools, so the vendored Pillow.libs are grafted the same way.
function install_patchelf_auditwheel {
    echo "getting correct auditwheel/patchelf"
    mv /usr/local/bin/patchelf /usr/local/bin/patchelf_
    curl -fsSL -o patchelf.tar.gz https://github.com/NixOS/patchelf/archive/0.10.tar.gz
    tar -xzf patchelf.tar.gz
    (cd patchelf-0.10 && patch -p1 -i ../patchelf-remove-zeroing.diff && ./bootstrap.sh && ./configure > /dev/null && make > /dev/null && make install > /dev/null)
    rm -rf patchelf.tar.gz patchelf-0.10
    # $PYTHON_EXE: on the PyPy leg `python` is the image's system python
    $PYTHON_EXE -m pip install auditwheel==3.1.1
    $PYTHON_EXE -m auditwheel --version
    patchelf --version
}

function pre_build {
    if [ -z "$IS_OSX" ]; then
        if [ "$MB_ML_VER" == "2014" ]; then
            # CentOS 7 is EOL: point yum at the vault
            sed -i 's/mirrorlist/#mirrorlist/g; s|#\?baseurl=http://mirror.centos.org|baseurl=http://vault.centos.org|g' /etc/yum.repos.d/CentOS-*.repo
            if [ "$(uname -m)" == "aarch64" ]; then
                # the vault has no aarch64 SCLo tree; devtoolset is already in the image
                sed -i 's/enabled=1/enabled=0/' /etc/yum.repos.d/CentOS-SCLo-*.repo
            fi
        fi
        install_patchelf_auditwheel
    fi
    # Any stuff that you need to do before you start building the wheels
    # Runs in the root directory of this repository.
    # pillow-depends pinned to the release-era commit (master moved on)
    curl -fsSL -o pillow-depends-master.zip https://github.com/python-pillow/pillow-depends/archive/503ff2ff53e2f0446aa06a4a6c6cb17361b108e2.zip
    rm -rf pillow-depends-master pillow-depends-503ff2ff53e2f0446aa06a4a6c6cb17361b108e2
    untar pillow-depends-master.zip
    mv pillow-depends-503ff2ff53e2f0446aa06a4a6c6cb17361b108e2 pillow-depends-master
    if [ -n "$IS_OSX" ]; then
        # Update to latest zlib for OS X build
        # zlib 1.2.11 zutil.h redefines fdopen() against current macOS SDKs; predefine it
        ORIGINAL_CFLAGS=$CFLAGS
        CFLAGS="$CFLAGS -Dfdopen=fdopen"
        build_new_zlib
        CFLAGS=$ORIGINAL_CFLAGS
    elif [ $MB_ML_VER -eq 2014 ]; then
        yum install -y cmake
    
        function get_cmake {
            echo cmake
        }

        function build_xz {
            yum install -y xz-devel
        }
    fi

    if [ -n "$IS_OSX" ]; then
        ORIGINAL_BUILD_PREFIX=$BUILD_PREFIX
        ORIGINAL_PKG_CONFIG_PATH=$PKG_CONFIG_PATH
        BUILD_PREFIX=`dirname $(dirname $(which python))`
        PKG_CONFIG_PATH="$BUILD_PREFIX/lib/pkgconfig"
    fi
    build_simple xcb-proto $LIBXCB_VERSION https://xcb.freedesktop.org/dist
    if [ -n "$IS_OSX" ]; then
        build_simple xproto 7.0.31 https://www.x.org/pub/individual/proto
        build_simple libXau 1.0.9 https://www.x.org/pub/individual/lib
        build_simple libpthread-stubs 0.4 https://xcb.freedesktop.org/dist
    else
        sed -i s/\${pc_sysrootdir\}// /usr/local/lib/pkgconfig/xcb-proto.pc
    fi
    build_simple libxcb $LIBXCB_VERSION https://xcb.freedesktop.org/dist
    if [ -n "$IS_OSX" ]; then
        BUILD_PREFIX=$ORIGINAL_BUILD_PREFIX
        PKG_CONFIG_PATH=$ORIGINAL_PKG_CONFIG_PATH
    fi
    
    # Custom flags to include both multibuild and jpeg defaults
    ORIGINAL_CFLAGS=$CFLAGS
    CFLAGS="$CFLAGS -g -O2"
    build_jpeg
    CFLAGS=$ORIGINAL_CFLAGS
    
    build_tiff
    build_libpng
    build_openjpeg
    build_lcms2

    if [ -n "$IS_OSX" ]; then
        # Custom flags to allow building on OS X 10.10 and 10.11
        build_giflib
        
        ORIGINAL_CPPFLAGS=$CPPFLAGS
        CPPFLAGS=""
    fi
    CFLAGS="$CFLAGS -O3 -DNDEBUG"
    build_libwebp
    CFLAGS=$ORIGINAL_CFLAGS
    if [ -n "$IS_OSX" ]; then
        CPPFLAGS=$ORIGINAL_CPPFLAGS
    fi

    if [ -n "$IS_OSX" ]; then
        # Custom freetype build
        build_simple freetype $FREETYPE_VERSION https://download.savannah.gnu.org/releases/freetype tar.gz --with-harfbuzz=no
    else
        build_freetype
    fi
}

function run_tests_in_repo {
    # Run Pillow tests from within source repo
    python selftest.py
    pytest
}

EXP_CODECS="jpg jpg_2000 libtiff zlib"
EXP_MODULES="freetype2 littlecms2 pil tkinter webp"
EXP_FEATURES="transp_webp webp_anim webp_mux xcb"

function run_tests {
    if [ -n "$IS_OSX" ]; then
        brew install openblas
        echo -e "[openblas]\nlibraries = openblas\nlibrary_dirs = /usr/local/opt/openblas/lib" >> ~/.numpy-site.cfg
    fi
    pip install numpy

    # Runs tests on installed distribution from an empty directory
    (cd ../Pillow && run_tests_in_repo)
    # Test against expected codecs, modules and features
    local ret=0
    local codecs=$(python -c 'from PIL.features import *; print(" ".join(sorted(get_supported_codecs())))')
    if [ "$codecs" != "$EXP_CODECS" ]; then
        echo "Codecs should be: '$EXP_CODECS'; but are '$codecs'"
        ret=1
    fi
    local modules=$(python -c 'from PIL.features import *; print(" ".join(sorted(get_supported_modules())))')
    if [ "$modules" != "$EXP_MODULES" ]; then
        echo "Modules should be: '$EXP_MODULES'; but are '$modules'"
        ret=1
    fi
    local features=$(python -c 'from PIL.features import *; print(" ".join(sorted(get_supported_features())))')
    if [ "$features" != "$EXP_FEATURES" ]; then
        echo "Features should be: '$EXP_FEATURES'; but are '$features'"
        ret=1
    fi
    return $ret
}
