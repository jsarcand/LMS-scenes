package Plugins::Scenes::Settings;

use strict;
use warnings;
use utf8;

use base qw(Slim::Web::Settings);

use Slim::Utils::Prefs;

my $prefs = preferences('plugin.scenes');

use constant SETTINGS_URL => 'plugins/Scenes/settings/basic.html';

sub name {
	my $name = 'PLUGIN_SCENES';
	return eval { Slim::Web::HTTP::CSRF->protectName($name) } || $name;
}

sub page {
	return eval { Slim::Web::HTTP::CSRF->protectURI(SETTINGS_URL) } || SETTINGS_URL;
}

sub needsClient {
	return 0;
}

# No pref names: the page writes through the scenes commands, not the settings form.
sub prefs {
	return ($prefs);
}

sub handler {
	my ($class, $client, $params, $callback, $httpClient, $response) = @_;
	return $class->SUPER::handler($client, $params, $callback, $httpClient, $response);
}

1;
