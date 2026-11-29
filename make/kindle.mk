KINDLE_DIR = $(PLATFORM_DIR)/kindle
# khome: a release is the whole of khome, named after the khome version
#        (khome-<build>-v<version>.zip), not after the KOReader engine inside it.
KINDLE_PACKAGE = khome-$(DIST)$(KODEDUG_SUFFIX)-v$(KHOME_VERSION).zip
KHOME_DIR = $(KINDLE_DIR)/khome

# Don't bundle launchpad on touch devices..
ifeq ($(TARGET), kindle-legacy)
  KINDLE_LEGACY_LAUNCHER = launchpad
endif

define UPDATE_PATH_EXCLUDES +=
tools
endef

update-prepare: all
	# ensure that the binaries were built for ARM
	file --dereference $(INSTALL_DIR)/koreader/luajit | grep ARM
	# Kindle launching scripts
	$(SYMLINK) $(KINDLE_DIR)/extensions $(INSTALL_DIR)/
	$(SYMLINK) $(KINDLE_DIR)/launchpad $(INSTALL_DIR)/
	$(SYMLINK) $(KINDLE_DIR)/koreader.sh $(INSTALL_DIR)/koreader/
	$(SYMLINK) $(KINDLE_DIR)/libkohelper.sh $(INSTALL_DIR)/koreader/
	$(SYMLINK) $(KINDLE_DIR)/libkohelper.sh $(INSTALL_DIR)/extensions/koreader/bin/
	$(SYMLINK) $(KINDLE_DIR)/wmctrl $(INSTALL_DIR)/koreader/
	# khome: the device side (boot job, supervisor, Recovery, installer, updater) goes
	#        in khome/, its Library items in documents/, and its KUAL menu in
	#        extensions/khome (a symlink kept in the source tree, like libkohelper.sh above).
	rm -rf $(INSTALL_DIR)/khome
	install -d $(INSTALL_DIR)/khome
	$(SYMLINK) $(KHOME_DIR)/bin $(KHOME_DIR)/khome.conf $(KHOME_DIR)/khome.cfg.sample $(INSTALL_DIR)/khome/
	sed -e 's|^RELEASE_REPO=.*|RELEASE_REPO=$(KHOME_RELEASE_REPO)|' $(KHOME_DIR)/release.cfg > $(INSTALL_DIR)/khome/release.cfg
	$(SYMLINK) $(KHOME_DIR)/documents $(INSTALL_DIR)/

update-zip: update-prepare
	$(strip $(call mkupdate,$(KINDLE_PACKAGE))) extensions khome documents $(KINDLE_LEGACY_LAUNCHER)

update: update-zip
