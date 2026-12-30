package ding

// Ding's name, version and packaging: their single source. scripts/package.sh reads them from here,
// each on a line of its own, for the desktop entry, the packages and the release.

APP_NAME :: "Ding"
VERSION :: "0.3.0"
APP_ID :: "md.ding.Ding"
DESCRIPTION :: "A modern, minimal Markdown viewer and editor"
CATEGORIES :: "Utility;TextEditor;"
MIME_TYPES :: []string{"text/markdown", "text/x-markdown"}
MAINTAINER :: "Nikola Markovic <markovic-nikola@users.noreply.github.com>"
HOMEPAGE :: "https://github.com/markovic-nikola/ding-md"
