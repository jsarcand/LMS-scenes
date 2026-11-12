package Plugins::Scenes::ProtocolHandler;

use strict;
use warnings;

use base qw(FileHandle);

sub overridePlayback {
	my ($class, $client, $url) = @_;
	return unless defined $url && $url =~ /^scene:/i;
	return unless $client;
	require Plugins::Scenes::Plugin;
	Plugins::Scenes::Plugin::runUrl($client, $url);
	return 1;
}

sub canDirectStream { return 0; }
sub isAudioURL { return 0; }
sub isRemote { return 0; }
sub contentType { return 'scene'; }

1;
