{
  description = "Document Autothing Platform Suite (DAPS) - A tool for publishing DocBook XML and AsciiDoc";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    daps-src = {
      # 4.0.beta19
      url = "github:openSUSE/daps/c00d2c59d5f60c4f487d51c2aa1d4cbfe1f5394a";
      flake = false;
    };
    suse-xsl = {
      url = "github:openSUSE/suse-xsl";
      flake = false;
    };
    geekodoc-src = {
      url = "github:openSUSE/geekodoc";
      flake = false;
    };
    # DocBook 5.1 Assembly Relax NG schema. Not shipped by nixpkgs (docbook5 is
    # 5.0.1 and predates assemblies), but DAPS >= 4.0.beta15 resolves
    # ASSEMBLY_RNG_URI for every DocBook 5 document, so it must be present.
    docbook-assembly-rng = {
      type = "file";
      url = "https://cdn.docbook.org/schema/5.1/rng/assembly.rng";
      flake = false;
    };
  };

  outputs = { self, nixpkgs, flake-utils, daps-src, suse-xsl, geekodoc-src, docbook-assembly-rng }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs {
          inherit system;
        };

        pythonEnv = pkgs.python3.withPackages (ps: with ps; [
          lxml
        ]);

        # nixpkgs' source-built ant runs the JDK 8 *JRE* JVM, which cannot find
        # javac (NixOS/nixpkgs#593503). Drop this once that fix is in nixpkgs.
        jing-trang = pkgs.jing-trang.overrideAttrs (old: {
          env = old.env // {
            JAVACMD = "${pkgs.jdk8_headless.home}/bin/java";
          };
        });

        suse-xsl-stylesheets = pkgs.stdenv.mkDerivation {
          pname = "suse-xsl-stylesheets";
          version = "2.95.36";
          src = suse-xsl;
          nativeBuildInputs = [ pkgs.sassc pkgs.libxml2 pkgs.perl pkgs.gnutar ];
          buildInputs = [ pkgs.bash ];
          
          postPatch = ''
            patchShebangs bin/
            substituteInPlace Makefile \
              --replace 'SHELL         := /bin/bash' 'SHELL         := ${pkgs.bash}/bin/bash'
          '';

          makeFlags = [
            "SHELL=${pkgs.bash}/bin/bash"
          ];

          installPhase = ''
            mkdir -p $out/share
            make install DESTDIR=$out PREFIX=/share SHELL=${pkgs.bash}/bin/bash XSL_INST_PATH=$out/share/xml/docbook/stylesheet/
          '';
        };

        docbook-assembly-schema = pkgs.runCommand "docbook-assembly-schema-5.1" { } ''
          mkdir -p $out/share/xml/docbook-assembly/rng
          cp ${docbook-assembly-rng} $out/share/xml/docbook-assembly/rng/assembly.rng
        '';

        # DocBook 5.2 Relax NG schemas (nixpkgs only has 5.0). Assemblies that
        # use 5.2-only elements such as <meta> fail to validate against 5.1.
        docbook52-schema = let
          fetchRng = name: hash: pkgs.fetchurl {
            url = "https://cdn.docbook.org/schema/5.2/rng/${name}";
            inherit hash;
          };
        in pkgs.runCommand "docbook-schema-5.2" { } ''
          mkdir -p $out/share/xml/docbook-5.2/rng
          cp ${fetchRng "assembly.rng" "sha256-SjNl+D03mFtNPx6Euq5eslnou9fqHW+MRQ9gQ+RALU4="} $out/share/xml/docbook-5.2/rng/assembly.rng
          cp ${fetchRng "docbookxi.rng" "sha256-WU8rybVE/7OBXnozyLln9Ctl/Is+bfwPYfS9vsJm6oQ="} $out/share/xml/docbook-5.2/rng/docbookxi.rng
          cp ${fetchRng "docbook.rng" "sha256-5E2jv6nbKktYshwz8uxEGRP0C5ncBEMKsw3cdFxylCE="} $out/share/xml/docbook-5.2/rng/docbook.rng
        '';

        # DAPS resolves ASSEMBLY_RNG_URI unconditionally for DocBook 5 documents,
        # substituting the detected DocBook 5.x version into the URI. DocBook 5.0
        # never defined an assembly schema, so map its URI onto the 5.1 one too.
        # The 5.2 entries make configure pick 5.2 as the default DocBook version.
        schemaCatalogEntries = let
          rewrite = uri: target: ''  <rewriteSystem systemIdStartString="${uri}" rewritePrefix="${target}"/>
  <rewriteURI uriStartString="${uri}" rewritePrefix="${target}"/>
'';
        in pkgs.lib.concatMapStrings (v:
          rewrite "http://docbook.org/xml/${v}/rng/assembly.rng"
            "file://${docbook-assembly-schema}/share/xml/docbook-assembly/rng/assembly.rng"
        ) [ "5.0" "5.1" ]
        + rewrite "http://docbook.org/xml/5.2/rng/"
            "file://${docbook52-schema}/share/xml/docbook-5.2/rng/";

        # DAPS's assembly/assemble.xsl imports the upstream DocBook one and relies
        # on templates (mode="ref.content.nodes") added after the 1.79.2 release
        # that nixpkgs ships. Overlay the assembly stylesheets from upstream master.
        docbook-xsl-ns = let
          rev = "efd62655c11cc8773708df7a843613fa1e932bf8";
          fetchXsl = name: hash: pkgs.fetchurl {
            url = "https://raw.githubusercontent.com/docbook/xslt10-stylesheets/${rev}/xsl/assembly/${name}";
            inherit hash;
          };
          dir = "share/xml/docbook-xsl-ns";
        in pkgs.runCommand "docbook-xsl-ns-${pkgs.docbook_xsl_ns.version}-assembly-${builtins.substring 0 7 rev}" { } ''
          cp -rs ${pkgs.docbook_xsl_ns} $out
          chmod -R u+w $out
          # find-xml-catalogs and relative rewritePrefix both want a real catalog file here
          cp --remove-destination ${pkgs.docbook_xsl_ns}/${dir}/catalog.xml $out/${dir}/catalog.xml
          cp --remove-destination ${fetchXsl "assemble.xsl" "sha256-UwETP6ykXtLMmHL2ihfFXdKiG5uRtQvNtvApWzAi7o0="} $out/${dir}/assembly/assemble.xsl
          cp ${fetchXsl "effectivity.xsl" "sha256-CLMcxuOO+bjx70tdNNolO6CQFv34IEEPEV1M/AMTCf4="} $out/${dir}/assembly/effectivity.xsl
        '';

        geekodoc = pkgs.stdenv.mkDerivation {
          pname = "geekodoc";
          version = "2.0";
          src = geekodoc-src;
          nativeBuildInputs = [
            pkgs.util-linux
            jing-trang
            pkgs.python3Packages.rnginline
            pkgs.libxml2
            pkgs.bash
          ];
          buildInputs = [ pkgs.bash ];

          postPatch = ''
            patchShebangs build.sh tests/run-tests.sh
            substituteInPlace build.sh \
              --replace 'source /etc/os-release || exit_on_error "File /etc/os-release not found"' 'echo "Bypassing os-release check"'
          '';

          buildPhase = ''
            ./build.sh
          '';

          installPhase = ''
            mkdir -p $out/share/xml/geekodoc
            cp -r build/geekodoc/rng $out/share/xml/geekodoc/
            mkdir -p $out/etc/xml/catalog.d
            sed 's_uri="../geekodoc/_uri="_g' catalog.d/geekodoc.xml > $out/etc/xml/catalog.d/geekodoc.xml
            # Update the xml:base in catalog.d/geekodoc.xml
            substituteInPlace $out/etc/xml/catalog.d/geekodoc.xml \
              --replace '<group id="geekodoc">' '<group id="geekodoc" xml:base="file://'"$out"'/share/xml/geekodoc/">'
          '';
        };

        makeDaps = {
          withPdf ? true,
          withEpub ? true,
          withGraphics ? true,
          withAsciidoc ? true,
          withDiagrams ? true,
        }@args:
        let
          runtimeDeps = with pkgs; [
            bash
            coreutils
            gnused
            gnugrep
            gnumake
            libxml2
            libxslt
            jing-trang
            poppler-utils
            imagemagick
            optipng
            xmlstarlet
            w3m
            zip
            util-linux
            which
            pythonEnv
          ]
          ++ pkgs.lib.optional withAsciidoc asciidoctor
          ++ pkgs.lib.optional withPdf fop
          ++ pkgs.lib.optional withDiagrams ditaa
          ++ pkgs.lib.optional withEpub epubcheck
          ++ pkgs.lib.optional withGraphics inkscape;

          # FOP's font auto-detection does not look in NixOS font directories,
          # so register the fonts the SUSE stylesheets ask for explicitly.
          # Charis >= 7 renamed its family from "Charis SIL" to "Charis".
          fopFontConfig = let
            charis = style: weight: file: pkgs.lib.concatMapStrings (name: ''
     <font kerning="yes" embed-url="${pkgs.charis}/share/fonts/truetype/${file}" embedding-mode="subset">
      <font-triplet name="${name}" style="${style}" weight="${weight}"/>
     </font>
'') [ "Charis SIL" "CharisSIL" ];
          in pkgs.lib.concatMapStrings (font: ''
     <directory recursive="true">${font}/share/fonts</directory>
'') (with pkgs; [ dejavu_fonts open-sans freefont_ttf ])
          + charis "normal" "normal" "Charis-Regular.ttf"
          + charis "italic" "normal" "Charis-Italic.ttf"
          + charis "normal" "500" "Charis-Medium.ttf"
          + charis "italic" "500" "Charis-MediumItalic.ttf"
          + charis "normal" "600" "Charis-SemiBold.ttf"
          + charis "italic" "600" "Charis-SemiBoldItalic.ttf"
          + charis "normal" "bold" "Charis-Bold.ttf"
          + charis "italic" "bold" "Charis-BoldItalic.ttf";
        in
        pkgs.stdenv.mkDerivation rec {
          pname = "daps";
          version = "4.0.beta19";

          src = daps-src;

          nativeBuildInputs = with pkgs; [
            autoconf
            automake
            libtool
            makeWrapper
            pkg-config
          ] ++ runtimeDeps;

          buildInputs = with pkgs; [
            pythonEnv
            libxml2
            libxslt
            docbook_xml_dtd_412
            docbook_xml_dtd_42
            docbook_xml_dtd_43
            docbook_xml_dtd_44
            docbook_xml_dtd_45
            docbook_xsl
            docbook-xsl-ns
            docbook5
            suse-xsl-stylesheets
            geekodoc
          ] ++ runtimeDeps;

          postPatch = ''
            # Use our synthetic catalog as the main XML catalog file
            substituteInPlace etc/config.in \
              --replace 'XML_MAIN_CATALOG="/etc/xml/catalog"' 'XML_MAIN_CATALOG="@root_catalog@"'

            # getentityname.py hardcodes /etc/xml/catalog, which does not exist on NixOS.
            # Let it honour XML_MAIN_CATALOG, which the wrapper and the config already set.
            substituteInPlace libexec/getentityname.py \
              --replace 'import os.path' 'import os' \
              --replace 'MAINCATALOG = "/etc/xml/catalog"' 'MAINCATALOG = os.environ.get("XML_MAIN_CATALOG") or "/etc/xml/catalog"'

            # Run the Python helper scripts with our pythonEnv, which provides lxml
            substituteInPlace etc/config.in \
              --replace 'PYTHON=""' 'PYTHON="${pythonEnv}/bin/python3"'

            # lxml >= 5 resolves only internal entities by default, so an external
            # parameter entity (%entities; in a DOCTYPE) stays undeclared and every
            # entity it defines fails the well-formedness and table checks.
            substituteInPlace libexec/validate-tables.py \
              --replace-fail 'etree.XMLParser(load_dtd=True, huge_tree=True)' 'etree.XMLParser(load_dtd=True, huge_tree=True, resolve_entities=True)'

            # Allow configure to accept root_catalog from environment
            substituteInPlace configure.ac \
              --replace 'root_catalog="/etc/xml/catalog"' 'root_catalog="''${root_catalog:-/etc/xml/catalog}"'

            # Remove hardcoded FHS paths to make, xsltproc, and xmlcatalog
            substituteInPlace lib/daps_functions \
              --replace 'MAKE_BIN="/usr/bin/make"' 'MAKE_BIN="make"' \
              --replace 'MAKE_BIN="/usr/bin/remake"' 'MAKE_BIN="remake"'
            substituteInPlace libexec/daps-xslt \
              --replace 'XSLTPROC="/usr/bin/xsltproc"' 'XSLTPROC="xsltproc"' \
              --replace 'SAXON="/usr/bin/saxon"' 'SAXON="saxon"'
            substituteInPlace libexec/xml_cat_resolver \
              --replace '_XMLCATALOG=/usr/bin/xmlcatalog' '_XMLCATALOG=xmlcatalog'
            substituteInPlace etc/config.in \
              --replace 'XSLTPROCESSOR="/usr/bin/xsltproc"' 'XSLTPROCESSOR="xsltproc"'

            # Remove hardcoded FHS path to bash in makefiles
            # (xmlstarlet is resolved from PATH by bin/daps.in since 4.0.beta15)
            substituteInPlace make/common_variables.mk \
              --replace 'SHELL := /bin/bash' 'SHELL := bash'

            # Fix hardcoded autoconf paths in Makefile.am and Makefile.in to support standard DESTDIR / sysconfdir overriding.
            # Match on the variable name: upstream alternates between aligned and single-space assignments.
            for file in Makefile.am Makefile.in; do
              sed -i -E 's#^(dapsconfdir|catalogdir|emacssitedir|bashcompletiondir|htmldocdir)([[:space:]]*=[[:space:]]*)@(sysconfdir|datadir|docdir)@#\1\2$(\3)#' $file
              if grep -qE '^(dapsconfdir|catalogdir|emacssitedir|bashcompletiondir|htmldocdir)[[:space:]]*=[[:space:]]*@(sysconfdir|datadir|docdir)@' $file; then
                echo "ERROR: unpatched autoconf install directories remain in $file" >&2
                exit 1
              fi
            done

            # Bypass path validation during Nix builds to prevent failing on non-existent absolute paths
            substituteInPlace bin/daps.in \
              --replace '-d $MYPATH || -f $MYPATH' '-d $MYPATH || -f $MYPATH || -n "$NIX_BUILD_TOP"'

            # Inject path translation code into bin/daps.in to redirect absolute FHS paths to Nix store
            substituteInPlace bin/daps.in \
              --replace 'MYPATH=''${MYPATH%/}' 'MYPATH=''${MYPATH%/}

    # Rewrite /usr/share/xml/docbook/stylesheet/ to the Nix store path of suse-xsl-stylesheets
    if [[ $MYPATH =~ ^/usr/share/xml/docbook/stylesheet/(.*) ]]; then
        local RELPATH="''${BASH_REMATCH[1]}"
        if [[ -d "${suse-xsl-stylesheets}/share/xml/docbook/stylesheet/$RELPATH" ]]; then
            MYPATH="${suse-xsl-stylesheets}/share/xml/docbook/stylesheet/$RELPATH"
        fi
    fi

    # Rewrite /usr/share/xml/geekodoc/ to the Nix store path of geekodoc
    if [[ $MYPATH =~ ^/usr/share/xml/geekodoc/(.*) ]]; then
        local RELPATH="''${BASH_REMATCH[1]}"
        if [[ -e "${geekodoc}/share/xml/geekodoc/$RELPATH" ]]; then
            MYPATH="${geekodoc}/share/xml/geekodoc/$RELPATH"
        fi
    fi'

            # Make all template files executable
            chmod +x bin/*.in etc/*.in libexec/* autobuild/*.in
            patchShebangs bin/ etc/ libexec/ autobuild/

            # Prevent REPL_PATH from corrupting bash pattern substitutions in bin/daps.in and bin/daps-xmlformat.in
            substituteInPlace bin/daps.in \
              --replace 'ADOC_POST_STYLE=''${ADOC_POST_STYLE/#@pkgdatadir\@/''${DAPSROOT}}' 'ADOC_POST_STYLE=''${ADOC_POST_STYLE/#\/usr\/share\/daps/''${DAPSROOT}}' \
              --replace 'ADOC_SET_STYLE=''${ADOC_SET_STYLE/#@pkgdatadir\@/''${DAPSROOT}}' 'ADOC_SET_STYLE=''${ADOC_SET_STYLE/#\/usr\/share\/daps/''${DAPSROOT}}' \
              --replace 'FOP_WRAPPER=''${FOP_WRAPPER/#@pkgdatadir\@/''${DAPSROOT}}' 'FOP_WRAPPER=''${FOP_WRAPPER/#\/usr\/share\/daps/''${DAPSROOT}}' \
              --replace 'JING_WRAPPER=''${JING_WRAPPER/#@pkgdatadir\@/''${DAPSROOT}}' 'JING_WRAPPER=''${JING_WRAPPER/#\/usr\/share\/daps/''${DAPSROOT}}' \
              --replace 'META_STYLE=''${META_STYLE/#@pkgdatadir\@/''${DAPSROOT}}' 'META_STYLE=''${META_STYLE/#\/usr\/share\/daps/''${DAPSROOT}}' \
              --replace 'XEP_WRAPPER=''${XEP_WRAPPER/#@pkgdatadir\@/''${DAPSROOT}}' 'XEP_WRAPPER=''${XEP_WRAPPER/#\/usr\/share\/daps/''${DAPSROOT}}' \
              --replace 'FOP_CONFIG_FILE=''${FOP_CONFIG_FILE/#@sysconfdir\@\/daps/''${DAPSROOT}/etc}' 'FOP_CONFIG_FILE=''${FOP_CONFIG_FILE/#\/etc\/daps/''${DAPSROOT}/etc}' \
              --replace 'XEP_CONFIG_FILE=''${XEP_CONFIG_FILE/#@sysconfdir\@\/daps/''${DAPSROOT}/etc}' 'XEP_CONFIG_FILE=''${XEP_CONFIG_FILE/#\/etc\/daps/''${DAPSROOT}/etc}' \
              --replace 'XMLFORMAT_CONFIG_FILE=''${XMLFORMAT_CONFIG_FILE/#@sysconfdir\@\/daps/''${DAPSROOT}/etc}' 'XMLFORMAT_CONFIG_FILE=''${XMLFORMAT_CONFIG_FILE/#\/etc\/daps/''${DAPSROOT}/etc}'

            substituteInPlace bin/daps-xmlformat.in \
              --replace 'XMLFORMAT_CONFIG_FILE=''${XMLFORMAT_CONFIG_FILE/#@sysconfdir\@\/daps/''${DAPSROOT}/etc}' 'XMLFORMAT_CONFIG_FILE=''${XMLFORMAT_CONFIG_FILE/#\/etc\/daps/''${DAPSROOT}/etc}'

            # Patch Makefiles to ensure copied/symlinked static assets from the Nix store are made writable.
            # This prevents permission denied errors on cleanups (e.g. make clean / rm -rf).
            substituteInPlace make/html.mk \
              --replace '  ifneq "$(HTML_CSS)" "none"
	$(HTML_GRAPH_COMMAND) $(HTML_CSS) $(HTML_DIR)/static/css/
  endif
endif' '  ifneq "$(HTML_CSS)" "none"
	$(HTML_GRAPH_COMMAND) $(HTML_CSS) $(HTML_DIR)/static/css/
  endif
endif
	chmod -R +w $(HTML_DIR)/static || true'

            substituteInPlace make/webhelp.mk \
              --replace '  ifneq "$(HTML_CSS)" "none"
	$(HTML_GRAPH_COMMAND) $(HTML_CSS) $(WEBHELP_DIR)/static/css/
  endif
endif' '  ifneq "$(HTML_CSS)" "none"
	$(HTML_GRAPH_COMMAND) $(HTML_CSS) $(WEBHELP_DIR)/static/css/
  endif
endif
	chmod -R +w $(WEBHELP_DIR)/static || true'

            substituteInPlace make/epub.mk \
              --replace '	cp -rs --remove-destination $(STYLEIMG)/* $(EPUB_STATIC)
  ifneq "$(strip $(EPUB_CSS))" ""
	cp -s --remove-destination $(EPUB_CSS) $(EPUB_OEBPS)
  endif' '	cp -rs --remove-destination $(STYLEIMG)/* $(EPUB_STATIC)
  ifneq "$(strip $(EPUB_CSS))" ""
	cp -s --remove-destination $(EPUB_CSS) $(EPUB_OEBPS)
  endif
	chmod -R +w $(EPUB_TMPDIR) || true'
          '';

          preConfigure = ''
            # Create a build-time wrapper for xmlcatalog to filter out "No entry for" stdout messages
            mkdir -p $TMPDIR/bin
            cat <<EOF > $TMPDIR/bin/xmlcatalog
            #!${pkgs.bash}/bin/bash
            out=\$(${pkgs.libxml2}/bin/xmlcatalog "\$@")
            status=\$?
            echo "\$out" | grep -v "^No entry for" || true
            exit \$status
            EOF
            chmod +x $TMPDIR/bin/xmlcatalog
            export PATH=$TMPDIR/bin:$PATH

            # Generate a synthetic root catalog file containing references to all buildInputs catalogs
            echo "XML_CATALOG_FILES inside build is: $XML_CATALOG_FILES"
            mkdir -p build/xml
            export root_catalog="$PWD/build/xml/catalog.xml"
            echo "<?xml version=\"1.0\"?>" > "$root_catalog"
            echo "<!DOCTYPE catalog PUBLIC \"-//OASIS//DTD XML Catalogs V1.0//EN\" \"http://www.oasis-open.org/committees/entity/release/1.0/catalog.dtd\">" >> "$root_catalog"
            echo "<catalog xmlns=\"urn:oasis:names:tc:entity:xmlns:xml:catalog\">" >> "$root_catalog"
            for cat in $XML_CATALOG_FILES; do
              echo "  <nextCatalog catalog=\"$cat\"/>" >> "$root_catalog"
            done
            # Add build-time explicit local redirects for standard DocBook 4.5 DTD and DocBook 5.0 schemas to bypass missing SYSTEM mapping in standard nixpkgs catalogs
            echo "  <rewriteSystem systemIdStartString=\"http://www.docbook.org/xml/4.5/\" rewritePrefix=\"file://${pkgs.docbook_xml_dtd_45}/xml/dtd/docbook/\"/>" >> "$root_catalog"
            echo "  <rewriteURI uriStartString=\"http://www.docbook.org/xml/4.5/\" rewritePrefix=\"file://${pkgs.docbook_xml_dtd_45}/xml/dtd/docbook/\"/>" >> "$root_catalog"
            echo "  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/4.5/\" rewritePrefix=\"file://${pkgs.docbook_xml_dtd_45}/xml/dtd/docbook/\"/>" >> "$root_catalog"
            echo "  <rewriteURI uriStartString=\"http://docbook.org/xml/4.5/\" rewritePrefix=\"file://${pkgs.docbook_xml_dtd_45}/xml/dtd/docbook/\"/>" >> "$root_catalog"
            echo "  <rewriteSystem systemIdStartString=\"http://www.oasis-open.org/docbook/xml/4.5/\" rewritePrefix=\"file://${pkgs.docbook_xml_dtd_45}/xml/dtd/docbook/\"/>" >> "$root_catalog"
            echo "  <rewriteURI uriStartString=\"http://www.oasis-open.org/docbook/xml/4.5/\" rewritePrefix=\"file://${pkgs.docbook_xml_dtd_45}/xml/dtd/docbook/\"/>" >> "$root_catalog"
            echo "  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/5.0/rng/\" rewritePrefix=\"file://${pkgs.docbook5}/share/xml/docbook-5.0/rng/\"/>" >> "$root_catalog"
            echo "  <rewriteURI uriStartString=\"http://docbook.org/xml/5.0/rng/\" rewritePrefix=\"file://${pkgs.docbook5}/share/xml/docbook-5.0/rng/\"/>" >> "$root_catalog"
            echo "  <rewriteSystem systemIdStartString=\"http://www.oasis-open.org/docbook/xml/5.0/rng/\" rewritePrefix=\"file://${pkgs.docbook5}/share/xml/docbook-5.0/rng/\"/>" >> "$root_catalog"
            echo "  <rewriteURI uriStartString=\"http://docbook.org/xml/5.0/rng/\" rewritePrefix=\"file://${pkgs.docbook5}/share/xml/docbook-5.0/rng/\"/>" >> "$root_catalog"
            echo "  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/5.1/rng/\" rewritePrefix=\"file://${pkgs.docbook5}/share/xml/docbook-5.0/rng/\"/>" >> "$root_catalog"
            echo "  <rewriteURI uriStartString=\"http://docbook.org/xml/5.1/rng/\" rewritePrefix=\"file://${pkgs.docbook5}/share/xml/docbook-5.0/rng/\"/>" >> "$root_catalog"
            echo "  <rewriteSystem systemIdStartString=\"http://www.oasis-open.org/docbook/xml/5.1/rng/\" rewritePrefix=\"file://${pkgs.docbook5}/share/xml/docbook-5.0/rng/\"/>" >> "$root_catalog"
            echo "  <rewriteURI uriStartString=\"http://www.oasis-open.org/docbook/xml/5.1/rng/\" rewritePrefix=\"file://${pkgs.docbook5}/share/xml/docbook-5.0/rng/\"/>" >> "$root_catalog"
            printf '%s' ${pkgs.lib.escapeShellArg schemaCatalogEntries} >> "$root_catalog"
            echo "</catalog>" >> "$root_catalog"

            export XML_CATALOG_FILES="$root_catalog $XML_CATALOG_FILES"

            # Point the build config to the build-time synthetic catalog
            substituteInPlace etc/config.in --replace '@root_catalog@' "$root_catalog"

            # Remove etc/config symlink if it exists to prevent self-truncation when pre-generating config
            rm -f etc/config

            # Pre-generate etc/config so it exists when the manuals are built during make
            sed -e "s|@sysconfdir@|/etc|g" \
                -e "s|@bindir@|/usr/bin|g" \
                -e "s|@pkgdatadir@|$PWD|g" \
                -e "s|@datadir@|/usr/share|g" \
                -e "s|@prefix@|/usr|g" \
                -e "s|@db5version@|5.0|g" \
                -e "s|@PACKAGE_VERSION@|${version}|g" \
                etc/config.in > etc/config
            ls -lh etc/config || true

            echo "Querying XML catalog for docbook-xsl-ns URI..."
            xmlcatalog "$root_catalog" "http://docbook.sourceforge.net/release/xsl-ns/current/"

            # Generate the configure script
            bash ./autogen.sh
          '';

          preBuild = ''
            export PATH=$TMPDIR/bin:$PATH
          '';

          configureFlags = [
            "--disable-edit-rootcatalog"
            "--sysconfdir=/etc"
          ];

          installFlags = [
            "sysconfdir=\$(out)/etc"
          ];

          postInstall = ''
            # Generate the final runtime synthetic XML catalog in the Nix store
            mkdir -p $out/share/xml
            local cat_file="$out/share/xml/catalog.xml"
            echo "<?xml version=\"1.0\"?>" > "$cat_file"
            echo "<!DOCTYPE catalog PUBLIC \"-//OASIS//DTD XML Catalogs V1.0//EN\" \"http://www.oasis-open.org/committees/entity/release/1.0/catalog.dtd\">" >> "$cat_file"
            echo "<catalog xmlns=\"urn:oasis:names:tc:entity:xmlns:xml:catalog\">" >> "$cat_file"
            for cat in $XML_CATALOG_FILES; do
              echo "  <nextCatalog catalog=\"$cat\"/>" >> "$cat_file"
            done
            # Delegate to DAPS's own private catalog file for its custom stylesheets and schemas
            echo "  <nextCatalog catalog=\"$out/etc/xml/catalog.d/daps.xml\"/>" >> "$cat_file"
            # Delegate to GeekoDoc's catalog so urn:x-suse:* schema URNs resolve
            echo "  <nextCatalog catalog=\"${geekodoc}/etc/xml/catalog.d/geekodoc.xml\"/>" >> "$cat_file"
            echo "</catalog>" >> "$cat_file"

            # Create a runtime wrapper for xmlcatalog to filter out "No entry for" stdout messages
            mkdir -p $out/libexec
            cat <<EOF > $out/libexec/xmlcatalog
            #!${pkgs.bash}/bin/bash
            out=\$(${pkgs.libxml2}/bin/xmlcatalog "\$@")
            status=\$?
            echo "\$out" | grep -v "^No entry for" || true
            exit \$status
            EOF
            chmod +x $out/libexec/xmlcatalog

            # Point the installed DAPS config to our runtime synthetic catalog
            substituteInPlace $out/etc/daps/config \
              --replace "$root_catalog" "$cat_file"

            # Point the installed DAPS private catalog base to our Nix store share directory
            # and add rewrite rules to redirect absolute /usr/share/daps/daps-xslt/, stylesheet, and geekodoc paths to the Nix store
            substituteInPlace $out/etc/xml/catalog.d/daps.xml \
              --replace "file:///usr/share/daps/daps-xslt/" "file://$out/share/daps/daps-xslt/" \
              --replace "</catalog>" "  <rewriteSystem systemIdStartString=\"/usr/share/daps/daps-xslt/\" rewritePrefix=\"file://$out/share/daps/daps-xslt/\"/>\n  <rewriteURI uriStartString=\"/usr/share/daps/daps-xslt/\" rewritePrefix=\"file://$out/share/daps/daps-xslt/\"/>\n  <rewriteSystem systemIdStartString=\"file:///usr/share/daps/daps-xslt/\" rewritePrefix=\"file://$out/share/daps/daps-xslt/\"/>\n  <rewriteURI uriStartString=\"file:///usr/share/daps/daps-xslt/\" rewritePrefix=\"file://$out/share/daps/daps-xslt/\"/>\n  <rewriteSystem systemIdStartString=\"/usr/share/xml/docbook/stylesheet/\" rewritePrefix=\"file://${suse-xsl-stylesheets}/share/xml/docbook/stylesheet/\"/>\n  <rewriteURI uriStartString=\"/usr/share/xml/docbook/stylesheet/\" rewritePrefix=\"file://${suse-xsl-stylesheets}/share/xml/docbook/stylesheet/\"/>\n  <rewriteSystem systemIdStartString=\"/usr/share/xml/geekodoc/\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/\"/>\n  <rewriteURI uriStartString=\"/usr/share/xml/geekodoc/\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/\"/>\n  <rewriteSystem systemIdStartString=\"file:///usr/share/xml/geekodoc/\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/\"/>\n  <rewriteURI uriStartString=\"file:///usr/share/xml/geekodoc/\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/\"/>\n  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/5.0/rng/docbookxi.rng\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rng\"/>\n  <rewriteURI uriStartString=\"http://docbook.org/xml/5.0/rng/docbookxi.rng\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rng\"/>\n  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/5.0/rng/docbookxi.rnc\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rnc\"/>\n  <rewriteURI uriStartString=\"http://docbook.org/xml/5.0/rng/docbookxi.rnc\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rnc\"/>\n  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/5.0/rng/docbook.rng\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rng\"/>\n  <rewriteURI uriStartString=\"http://docbook.org/xml/5.0/rng/docbook.rng\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rng\"/>\n  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/5.0/rng/docbook.rnc\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rnc\"/>\n  <rewriteURI uriStartString=\"http://docbook.org/xml/5.0/rng/docbook.rnc\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rnc\"/>\n  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/5.1/rng/docbookxi.rng\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rng\"/>\n  <rewriteURI uriStartString=\"http://docbook.org/xml/5.1/rng/docbookxi.rng\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rng\"/>\n  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/5.1/rng/docbookxi.rnc\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rnc\"/>\n  <rewriteURI uriStartString=\"http://docbook.org/xml/5.1/rng/docbookxi.rnc\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rnc\"/>\n  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/5.1/rng/docbook.rng\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rng\"/>\n  <rewriteURI uriStartString=\"http://docbook.org/xml/5.1/rng/docbook.rng\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rng\"/>\n  <rewriteSystem systemIdStartString=\"http://docbook.org/xml/5.1/rng/docbook.rnc\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rnc\"/>\n  <rewriteURI uriStartString=\"http://docbook.org/xml/5.1/rng/docbook.rnc\" rewritePrefix=\"file://${geekodoc}/share/xml/geekodoc/rng/2_5.2/geekodoc-v2-flat.rnc\"/>\n</catalog>"

            # Resolve the DocBook 5.x Assembly and 5.2 schema URIs to our bundled schemas
            substituteInPlace $out/etc/xml/catalog.d/daps.xml \
              --replace "</catalog>" ${pkgs.lib.escapeShellArg (schemaCatalogEntries + "</catalog>")}

          '' + pkgs.lib.optionalString withPdf ''
            substituteInPlace $out/etc/daps/fop/fop-daps.xml \
              --replace-fail '     <directory>/usr/share/fonts/truetype/</directory>
' ${pkgs.lib.escapeShellArg fopFontConfig} \
              --replace-fail '/usr/share/fonts/truetype/Poppins-' '${pkgs.poppins}/share/fonts/truetype/Poppins-'
          '' + ''
            # Wrap all installed binaries so they have runtime dependencies in PATH and the correct XML catalog
            for prog in $out/bin/*; do
              if [ -f "$prog" ] && [ -x "$prog" ]; then
                wrapProgram "$prog" \
                  --prefix PATH : $out/libexec:$out/bin:${pkgs.lib.makeBinPath runtimeDeps} \
                  --set XML_MAIN_CATALOG "$cat_file" \
                  --set XML_CATALOG_FILES "$cat_file"
              fi
            done
          '';

          passthru = {
            inherit runtimeDeps;
          };

          meta = with pkgs.lib; {
            description = "DocBook Authoring and Publishing Suite (DAPS)";
            homepage = "https://github.com/openSUSE/daps";
            license = licenses.gpl2Only;
            platforms = platforms.linux;
            mainProgram = "daps";
          };
        };

      in
      {
        packages.suse-xsl-stylesheets = suse-xsl-stylesheets;
        packages.geekodoc = geekodoc;
        packages.daps = pkgs.lib.makeOverridable makeDaps {};
        packages.default = self.packages.${system}.daps;

        devShells.default = pkgs.mkShell {
          buildInputs = self.packages.${system}.daps.runtimeDeps ++ (with pkgs; [
            autoconf
            automake
            libtool
            pkg-config
          ]);

          shellHook = ''
            # Generate local development synthetic XML catalog
            mkdir -p .dev-catalog
            export root_catalog="$PWD/.dev-catalog/catalog.xml"
            echo "<?xml version=\"1.0\"?>" > "$root_catalog"
            echo "<!DOCTYPE catalog PUBLIC \"-//OASIS//DTD XML Catalogs V1.0//EN\" \"http://www.oasis-open.org/committees/entity/release/1.0/catalog.dtd\">" >> "$root_catalog"
            echo "<catalog xmlns=\"urn:oasis:names:tc:entity:xmlns:xml:catalog\">" >> "$root_catalog"
            for cat in $XML_CATALOG_FILES; do
              echo "  <nextCatalog catalog=\"$cat\"/>" >> "$root_catalog"
            done
            echo "</catalog>" >> "$root_catalog"

            export XML_CATALOG_FILES="$root_catalog $XML_CATALOG_FILES"
            echo "DAPS Dev Shell loaded! Synthetic catalog created at: $root_catalog"
          '';
        };
      }
    );
}