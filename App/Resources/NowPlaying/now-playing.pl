# Loads Fluence's Now Playing bridge into the system Perl, an Apple binary that MediaRemote still answers.
# Usage: /usr/bin/perl now-playing.pl <path to libFluenceNowPlaying.dylib>
use strict;
use warnings;
use DynaLoader;

my $path = $ARGV[0] or die "usage: now-playing.pl <library>\n";
my $library = DynaLoader::dl_load_file($path, 0) or die DynaLoader::dl_error() . "\n";
my $symbol = DynaLoader::dl_find_symbol($library, "fluence_now_playing_run") or die "missing entry point\n";
DynaLoader::dl_install_xsub("main::run", $symbol);
run();
