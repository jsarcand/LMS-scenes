package Plugins::Scenes::Plugin;

use strict;
use warnings;
use utf8;

use base qw(Slim::Plugin::Base);

use Digest::MD5 qw(md5_hex);
use JSON::XS::VersionOneAndTwo qw(from_json to_json);
use Time::HiRes;
use URI::Escape qw(uri_escape_utf8 uri_unescape);

use Slim::Control::Request;
use Slim::Player::Client;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Timers;

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.scenes',
	defaultLevel => 'ERROR',
	description  => 'PLUGIN_SCENES',
});

my $prefs = preferences('plugin.scenes');
my $serverPrefs = preferences('server');

my %modules;
my %lastRun;
my %origPlaylist;
my %playing;
my %synced;
my %powerOn;
my %arm;
my %stopToken;
my $origButton;
my $clockToken = {};
my $stateReady = 0;

sub initPlugin {
	my $class = shift;

	$prefs->init({
		scenes     => [],
		powerOrder => [],
		clocks     => [],
		clockLast  => {},
		triggers   => [],
		sunLat     => '',
		sunLon     => '',
		lists      => [],
		cursors    => [],
		toggles    => {},
	});

	$class->SUPER::initPlugin(@_);

	_registerBuiltins();

	Slim::Control::Request::addDispatch(['scenes', 'menu', '_index', '_quantity'], [1, 1, 1, \&_menu]);
	Slim::Control::Request::addDispatch(['scenes', 'items', '_index', '_quantity'], [0, 1, 1, \&_items]);
	Slim::Control::Request::addDispatch(['scenes', 'modules', '_index', '_quantity'], [0, 1, 1, \&_modulesQuery]);
	Slim::Control::Request::addDispatch(['scenes', 'players', '_index', '_quantity'], [0, 1, 1, \&_players]);
	Slim::Control::Request::addDispatch(['scenes', 'favorites', '_index', '_quantity'], [0, 1, 1, \&_favorites]);
	Slim::Control::Request::addDispatch(['scenes', 'run', '_id'], [1, 0, 1, \&_runCmd]);
	Slim::Control::Request::addDispatch(['scenes', 'save'], [0, 0, 1, \&_save]);
	Slim::Control::Request::addDispatch(['scenes', 'delete'], [0, 0, 1, \&_delete]);
	Slim::Control::Request::addDispatch(['scenes', 'clocks'], [0, 1, 1, \&_clocksQuery]);
	Slim::Control::Request::addDispatch(['scenes', 'clocks', 'set'], [0, 0, 1, \&_clocksSet]);
	Slim::Control::Request::addDispatch(['scenes', 'doors'], [0, 1, 1, \&_doorsQuery]);
	Slim::Control::Request::addDispatch(['scenes', 'doors', 'set'], [0, 0, 1, \&_doorsSet]);
	Slim::Control::Request::addDispatch(['scenes', 'lists'], [0, 1, 1, \&_listsQuery]);
	Slim::Control::Request::addDispatch(['scenes', 'lists', 'save'], [0, 0, 1, \&_listsSave]);
	Slim::Control::Request::addDispatch(['scenes', 'lists', 'delete'], [0, 0, 1, \&_listsDelete]);
	Slim::Control::Request::addDispatch(['scenes', 'toggles'], [0, 1, 1, \&_togglesQuery]);
	Slim::Control::Request::addDispatch(['scenes', 'toggle'], [0, 0, 1, \&_toggleCmd]);
	Slim::Control::Request::addDispatch(['scenes', 'now'], [1, 1, 1, \&_nowQuery]);
	Slim::Control::Request::addDispatch(['scenes', 'tracktest'], [1, 1, 1, \&_trackTest]);
	Slim::Control::Request::addDispatch(['scenes', 'condtest'], [1, 1, 1, \&_condTest]);

	Slim::Control::Request::subscribe(\&_powerNote, [['power']]);
	Slim::Control::Request::subscribe(\&_playerEvent, [['playlist'], ['newsong', 'stop', 'pause', 'sync']]);
	Slim::Control::Request::subscribe(\&_syncNote, [['sync']]);

	require Plugins::Scenes::ProtocolHandler;
	Slim::Player::ProtocolHandlers->registerHandler(scene => 'Plugins::Scenes::ProtocolHandler');

	Slim::Control::Jive::registerPluginMenu([{
		stringToken => 'PLUGIN_SCENES',
		id          => 'pluginScenes',
		weight      => 25,
		node        => 'extras',
		actions     => {
			go => {
				cmd => ['scenes', 'menu'],
			},
		},
	}], 'extras');

	if (main::WEBUI) {
		require Plugins::Scenes::Settings;
		Plugins::Scenes::Settings->new;
	}
}

sub postinitPlugin {
	$origPlaylist{play} = Slim::Control::Request::addDispatch(
		['playlist', 'play', '_item', '_title', '_fadein'],
		[1, 0, 0, \&_playlist]
	);
	$origPlaylist{load} = Slim::Control::Request::addDispatch(
		['playlist', 'load', '_item'],
		[1, 0, 1, \&_playlist]
	);
	$origPlaylist{resume} = Slim::Control::Request::addDispatch(
		['playlist', 'resume', '_item'],
		[1, 0, 1, \&_playlist]
	);
	$origButton = Slim::Control::Request::addDispatch(
		['button', '_buttoncode', '_time', '_orFunction'],
		[1, 0, 0, \&_button]
	);
	_seedPlayerState();
	_armClock();
}

sub addModule {
	my ($class, $spec) = @_;
	return unless $spec && ref $spec eq 'HASH' && $spec->{id} && ref $spec->{run} eq 'CODE';
	$modules{$spec->{id}} = $spec;
}

sub _registerBuiltins {
	my $play   = 'Lecture';
	my $player = 'Platine';
	my $syncg  = 'Synchroniser';
	my $xfer   = 'Transférer';
	my $other  = 'Autres';

	addModule(__PACKAGE__, {
		id => 'power.all', title => 'Tout éteindre', group => $player,
		params => [],
		run => sub { my ($client, $p, $done) = @_; _powerExcept(undef); $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'power.others', title => 'Éteindre les autres', group => $player,
		params => [],
		run => sub { my ($client, $p, $done) = @_; _powerExcept($client && $client->id); $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'power.except', title => 'Éteindre tout sauf', group => $player,
		params => [{ id => 'player', type => 'player', label => 'Platine' }],
		run => sub {
			my ($client, $p, $done) = @_;
			_powerExcept($p->{player} || ($client && $client->id));
			$done->();
		},
	});
	addModule(__PACKAGE__, {
		id => 'sync.last', title => 'Rejoindre le dernier allumé', group => $syncg,
		params => [],
		run => sub { my ($client, $p, $done) = @_; _joinLast($client); $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'sync.playing', title => 'Rejoindre ce qui joue', group => $syncg,
		params => [],
		run => sub { my ($client, $p, $done) = @_; _joinPlaying($client); $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'sync.here', title => 'Tout le monde ici', group => $syncg,
		params => [],
		run => sub { my ($client, $p, $done) = @_; _everyoneHere($client); $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'sync.leave', title => 'Quitter le groupe', group => $syncg,
		params => [],
		run => sub { my ($client, $p, $done) = @_; $client->execute(['sync', '-']) if $client; $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'sync.with', title => 'Groupe avec', group => $syncg,
		params => [{ id => 'player', type => 'player', label => 'Platine' }],
		run => sub {
			my ($client, $p, $done) = @_;
			my $other = Slim::Player::Client::getClient($p->{player} || '');
			_toggleGroup($client, $other);
			$done->();
		},
	});
	addModule(__PACKAGE__, {
		id => 'pause.all', title => 'Silence', group => $play,
		params => [],
		run => sub { my ($client, $p, $done) = @_; _pauseAll(); $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'play.pause', title => 'Pause', group => $play,
		params => [],
		run => sub { my ($client, $p, $done) = @_; $client->execute(['pause', 1]) if $client; $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'play.toggle', title => 'Lecture ou pause', group => $play,
		params => [],
		run => sub { my ($client, $p, $done) = @_; $client->execute(['pause']) if $client; $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'play.play', title => 'Jouer', group => $play,
		params => [],
		run => sub { my ($client, $p, $done) = @_; $client->execute(['play']) if $client; $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'play.stop', title => 'Arrêt', group => $play,
		params => [],
		run => sub { my ($client, $p, $done) = @_; $client->execute(['stop']) if $client; $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'power.on', title => 'Allumer', group => $player,
		params => [],
		run => sub { my ($client, $p, $done) = @_; $client->execute(['power', 1]) if $client; $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'power.off', title => 'Éteindre', group => $player,
		params => [],
		run => sub { my ($client, $p, $done) = @_; $client->execute(['power', 0]) if $client; $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'transfer.to', title => 'Transférer à', group => $xfer,
		params => [{ id => 'player', type => 'player', label => 'Platine' }],
		run => sub {
			my ($client, $p, $done) = @_;
			my $to = Slim::Player::Client::getClient($p->{player} || '');
			_move($client, $to, $done);
		},
	});
	addModule(__PACKAGE__, {
		id => 'transfer.from', title => 'Récupérer de', group => $xfer,
		params => [{ id => 'player', type => 'player', label => 'Platine' }],
		run => sub {
			my ($client, $p, $done) = @_;
			my $from = Slim::Player::Client::getClient($p->{player} || '');
			_move($from, $client, $done);
		},
	});
	addModule(__PACKAGE__, {
		id => 'volume', title => 'Volume', group => $play,
		params => [
			{ id => 'mode', type => 'enum', label => 'Mode', values => [
				{ id => 'set', label => 'Niveau' },
				{ id => 'up', label => 'Monter' },
				{ id => 'down', label => 'Baisser' },
			]},
			{ id => 'value', type => 'number', label => 'Valeur', min => 0, max => 100 },
			{ id => 'floor', type => 'number', label => 'Plancher', min => 0, max => 100 },
			{ id => 'cap', type => 'number', label => 'Plafond', min => 0, max => 100 },
		],
		run => sub { my ($client, $p, $done) = @_; _volume($client, $p); $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'play.shuffle', title => 'Lecture aléatoire', group => $play,
		params => [{ id => 'mode', type => 'enum', label => 'Mode', values => [
			{ id => '0', label => 'Désactivé' },
			{ id => '1', label => 'Titres' },
			{ id => '2', label => 'Albums' },
		]}],
		run => sub { my ($client, $p, $done) = @_; _modeOnMaster($client, 'shuffle', $p->{mode}); $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'play.repeat', title => 'Répéter', group => $play,
		params => [{ id => 'mode', type => 'enum', label => 'Mode', values => [
			{ id => '0', label => 'Désactivé' },
			{ id => '1', label => 'Ce titre' },
			{ id => '2', label => 'Toute la liste' },
		]}],
		run => sub { my ($client, $p, $done) = @_; _modeOnMaster($client, 'repeat', $p->{mode}); $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'play.favorite', title => 'Lire un favori', group => $play,
		params => [{ id => 'item', type => 'favorite', label => 'Favori' }],
		run => sub {
			my ($client, $p, $done) = @_;
			if ($client && $p->{item}) {
				$client->execute(['favorites', 'playlist', 'play', 'item_id:' . $p->{item}]);
			}
			$done->();
		},
	});
	addModule(__PACKAGE__, {
		id => 'play.pick', title => 'Parcourir', group => $play,
		params => [
			{ id => 'list', type => 'list', label => 'Liste' },
			{ id => 'mode', type => 'enum', label => 'Sens', values => [
				{ id => 'next', label => 'Suivant' },
				{ id => 'prev', label => 'Précédent' },
				{ id => 'random', label => 'Aléatoire' },
			]},
		],
		run => \&_playPick,
	});
	addModule(__PACKAGE__, {
		id => 'sleep', title => 'Veille', group => $player,
		params => [{ id => 'minutes', type => 'number', label => 'Minutes', min => 0, max => 240 }],
		run => sub {
			my ($client, $p, $done) = @_;
			if ($client) {
				my $mins = int($p->{minutes} || 0);
				$mins = 0 if $mins < 0;
				$mins = 240 if $mins > 240;
				$client->execute(['sleep', $mins * 60]);
			}
			$done->();
		},
	});
	addModule(__PACKAGE__, {
		id => 'net.call', title => 'Appel', group => $other,
		params => [
			{ id => 'label', type => 'text', label => 'Nom' },
			{ id => 'url', type => 'text', label => 'Adresse' },
			{ id => 'method', type => 'enum', label => 'Méthode', values => [
				{ id => 'GET', label => 'GET' },
				{ id => 'POST', label => 'POST' },
			]},
			{ id => 'body', type => 'text', label => 'Corps' },
			{ id => 'wait', type => 'number', label => 'Attendre (s)', min => 0, max => 30 },
		],
		run => \&_httpCall,
	});
	my $flow = 'Enchaînement';
	addModule(__PACKAGE__, {
		id => 'if', title => 'Condition', group => $flow,
		branches => [
			{ id => 'then', label => 'Si vrai', key => 'V' },
			{ id => 'else', label => 'Sinon', key => 'S' },
		],
		params => [
			{ id => 'join', type => 'enum', label => 'Combinaison', values => [
				{ id => 'and', label => 'Toutes (ET)' },
				{ id => 'or', label => 'Une parmi (OU)' },
			]},
			{ id => 'cond', type => 'enum', label => 'Condition', values => [
				{ id => 'sun.down', label => 'Le soleil est couché' },
				{ id => 'synced', label => 'La platine est synchronisée' },
				{ id => 'time.range', label => 'Plage horaire' },
				{ id => 'day', label => 'Jour de la semaine' },
				{ id => 'play.state', label => 'État de lecture' },
				{ id => 'power', label => 'Alimentation' },
				{ id => 'volume', label => 'Volume' },
				{ id => 'track.contains', label => 'Le titre en cours contient' },
				{ id => 'source', label => 'Source' },
				{ id => 'sync.with', label => 'Synchronisée avec' },
				{ id => 'toggle.state', label => 'État d’une bascule' },
				{ id => 'sub.mode', label => 'Mode du caisson' },
				{ id => 'connected', label => 'Platine connectée' },
			]},
		],
		# Branches are run by _runSteps. This keeps the module in the catalogue.
		run => sub { my ($client, $p, $done) = @_; $done->(); },
	});
	addModule(__PACKAGE__, {
		id => 'wait', title => 'Attendre', group => $flow,
		params => [{ id => 'seconds', type => 'number', label => 'Secondes', min => 0, max => 600 }],
		run => sub {
			my ($client, $p, $done) = @_;
			my $seconds = int($p->{seconds} || 0);
			$seconds = 0 if $seconds < 0;
			$seconds = 600 if $seconds > 600;
			if ($seconds <= 0) {
				$done->();
				return;
			}
			my $token = {};
			Slim::Utils::Timers::setTimer($token, time() + $seconds, sub { $done->(); });
		},
	});
	addModule(__PACKAGE__, {
		id => 'notify', title => 'Notification', group => $flow,
		params => [{ id => 'text', type => 'text', label => 'Texte' }],
		run => sub {
			my ($client, $p, $done) = @_;
			my $text = _fill($client, $p->{text} || '', 0);
			_notify($client, $text, 5);
			$done->();
		},
	});
	addModule(__PACKAGE__, {
		id => 'toggle', title => 'Bascule A/B', group => $flow,
		branches => [
			{ id => 'then', label => 'État A', key => 'A' },
			{ id => 'else', label => 'État B', key => 'B' },
		],
		params => [{ id => 'key', type => 'text', label => 'Nom (optionnel)' }],
		# Branches are run by _runSteps. This keeps the module in the catalogue.
		run => sub { my ($client, $p, $done) = @_; $done->(); },
	});
	my %blurb = (
		'power.on'      => 'Allume cette platine.',
		'power.off'     => 'Éteint cette platine.',
		'power.all'     => 'Éteint toutes les platines. Les listes restent.',
		'power.others'  => 'Éteint les autres platines.',
		'power.except'  => 'Éteint toutes les platines, sauf celle choisie.',
		'sleep'         => 'Programme la veille de cette platine.',
		'play.pause'    => 'Met cette platine en pause.',
		'play.toggle'   => 'Bascule entre lecture et pause.',
		'play.play'     => 'Lance la lecture.',
		'play.stop'     => 'Arrête la lecture.',
		'pause.all'     => 'Met toutes les platines en pause.',
		'play.shuffle'  => 'Règle la lecture aléatoire.',
		'play.repeat'   => 'Règle la répétition.',
		'play.favorite' => 'Joue un favori.',
		'play.pick'     => 'Joue le favori suivant, précédent ou aléatoire d’une liste.',
		'volume'        => 'Règle le volume de cette platine.',
		'sync.last'     => 'Rejoint la dernière platine allumée.',
		'sync.playing'  => 'Rejoint une platine qui joue.',
		'sync.here'     => 'Amène les autres platines ici.',
		'sync.leave'    => 'Quitte le groupe et garde la lecture.',
		'sync.with'     => 'Quitte le groupe, ou rejoint la platine choisie.',
		'transfer.to'   => 'Envoie la liste en cours, puis éteint cette platine.',
		'transfer.from' => 'Prend la liste choisie, puis éteint cette platine.',
		'net.call'      => 'Appelle une adresse http.',
		'if'            => 'Joue la branche « Si vrai » ou « Sinon », selon une ou plusieurs conditions.',
		'wait'          => 'Attend avant l’étape suivante.',
		'notify'        => 'Affiche un texte sur la platine et dans Material.',
		'toggle'        => 'Joue l’état A ou l’état B, puis passe à l’autre. L’état est conservé après un redémarrage.',
	);
	for my $id (keys %blurb) {
		$modules{$id}{desc} = $blurb{$id} if $modules{$id};
	}
}

sub _jsonIn {
	my $raw = shift;
	return if !defined $raw || $raw eq '';
	utf8::encode($raw) if utf8::is_utf8($raw);
	return eval { from_json($raw) };
}

sub _jsonOut {
	my $text = to_json(shift);
	utf8::decode($text) unless utf8::is_utf8($text);
	return $text;
}

sub _realClients {
	my @out;
	for my $c (Slim::Player::Client::clients()) {
		next unless $c;
		my $model = eval { $c->model } || '';
		next if $model eq 'group';
		push @out, $c;
	}
	return @out;
}

sub _powerExcept {
	my $keep = shift || '';
	for my $c (_realClients()) {
		next if $keep && $c->id eq $keep;
		$c->execute(['power', 0]);
	}
}

sub _pauseAll {
	for my $c (_realClients()) {
		$c->execute(['pause', 1]) if $c->isPlaying();
	}
}

sub _masterOf {
	my $client = shift;
	return $client unless $client && $client->isSynced();
	my $master = eval { $client->controller->master() };
	return $master || $client;
}

sub _join {
	my ($self, $master) = @_;
	return unless $self && $master && $self->id ne $master->id;
	$self->execute(['power', 1]);
	$master->execute(['power', 1]) unless $master->power();
	$master->execute(['sync', $self->id]);
}

# Already in a sync group: this player leaves and keeps its own playback.
# Otherwise it joins the chosen player, or that player's group.
sub _toggleGroup {
	my ($client, $other) = @_;
	return unless $client;
	if ($client->isSynced()) {
		$client->execute(['sync', '-']);
		return;
	}
	return unless $other && $other->id ne $client->id;
	my $master = _isGroup($other) ? $other : _masterOf($other);
	_join($client, $master);
}

sub _joinLast {
	my $client = shift;
	return unless $client;
	$client->execute(['power', 1]);
	my $order = $prefs->get('powerOrder') || [];
	for my $id (@$order) {
		next if $id eq $client->id;
		my $other = Slim::Player::Client::getClient($id);
		next unless $other && $other->power();
		_join($client, _masterOf($other));
		return;
	}
}

sub _joinPlaying {
	my $client = shift;
	return unless $client;
	$client->execute(['power', 1]);
	for my $c (_realClients()) {
		next if $c->id eq $client->id;
		next unless $c->isPlaying();
		_join($client, _masterOf($c));
		return;
	}
}

sub _everyoneHere {
	my $client = shift;
	return unless $client;
	$client->execute(['power', 1]);
	for my $c (_realClients()) {
		next if $c->id eq $client->id;
		$c->execute(['power', 1]);
		$client->execute(['sync', $c->id]);
	}
}

sub _isGroup {
	my $client = shift;
	return 0 unless $client;
	my $model = eval { $client->model } || '';
	return $model eq 'group' ? 1 : 0;
}

sub _together {
	my ($a, $b) = @_;
	return 0 unless $a && $b && $a->isSynced();
	for my $buddy ($a->syncedWith()) {
		return 1 if $buddy && $buddy->id eq $b->id;
	}
	return 0;
}

# A group that yields to one of its members keeps the music on that member
# and stops the others. Same handoff Material uses for a group move.
sub _yieldGroup {
	my ($from, $to) = @_;
	my @others;
	# The member's partners are the other players in the group. Fall back to
	# whoever the group client itself lists.
	if (eval { $to->isSynced() }) {
		for my $buddy ($to->syncedWith()) {
			next unless $buddy && $buddy->id ne $from->id && !_isGroup($buddy);
			push @others, $buddy;
		}
	}
	if (!@others && eval { $from->isSynced() }) {
		for my $buddy ($from->syncedWith()) {
			next unless $buddy && $buddy->id ne $to->id && !_isGroup($buddy);
			push @others, $buddy;
		}
	}
	$to->execute(['power', 1]);
	$to->execute(['sync', '-']);
	for my $buddy (@others) {
		$buddy->execute(['playlist', 'clear']);
		$buddy->execute(['power', 0]);
	}
	$from->execute(['playlist', 'clear']);
	$from->execute(['power', 0]);
}

# Sync onto a group player is unreliable until the group is power-cycled.
sub _kickGroup {
	my ($to, $was, $index, $done) = @_;
	my $args = { was => $was, index => $index, done => $done };
	$to->execute(['power', 0]);
	Slim::Utils::Timers::setTimer($to, Time::HiRes::time() + 1, sub {
		my ($client, $pass) = @_;
		unless ($client) {
			$pass->{done}->() if $pass && $pass->{done};
			return;
		}
		$client->execute(['power', 1]);
		$client->execute(['power', 0]);
		Slim::Utils::Timers::setTimer($client, Time::HiRes::time() + 1, sub {
			my ($client2, $pass2) = @_;
			unless ($client2) {
				$pass2->{done}->() if $pass2 && $pass2->{done};
				return;
			}
			$client2->execute(['power', 1]);
			if ($pass2->{was}) {
				$client2->execute(['playlist', 'index', $pass2->{index}]);
				$client2->execute(['play']);
			}
			$pass2->{done}->() if $pass2->{done};
		}, $pass);
	}, $args);
}

sub _move {
	my ($from, $to, $done) = @_;
	unless ($from && $to && $from->id ne $to->id) {
		$done->();
		return;
	}
	if (_together($from, $to) || _together($to, $from)) {
		if (_isGroup($from)) {
			_yieldGroup($from, $to);
		} else {
			$from->execute(['sync', '-']);
			$from->execute(['playlist', 'clear']);
			$from->execute(['power', 0]);
			$to->execute(['power', 1]);
		}
		$done->();
		return;
	}
	my $was = $from->isPlaying() ? 1 : 0;
	my $index = eval { Slim::Player::Source::playingSongIndex($from) };
	$index = 0 unless defined $index;
	$to->execute(['power', 1]);
	$from->execute(['sync', $to->id]);
	$from->execute(['sync', '-']);
	$from->execute(['playlist', 'clear']);
	$from->execute(['power', 0]);
	if (_isGroup($to)) {
		_kickGroup($to, $was, $index, $done);
		return;
	}
	if ($was) {
		$to->execute(['playlist', 'index', $index]);
		$to->execute(['play']);
	}
	$done->();
}

sub _audioClient {
	my $client = shift;
	return unless $client;
	return _masterOf($client);
}

sub _modeOnMaster {
	my ($client, $which, $mode) = @_;
	my $target = _audioClient($client);
	return unless $target;
	$mode = 0 unless defined $mode && $mode =~ /^[012]$/;
	$target->execute(['playlist', $which, $mode]);
}

sub _volume {
	my ($client, $p) = @_;
	return unless $client;
	my $cur = $client->volume();
	$cur = 0 unless defined $cur;
	my $value = int($p->{value} || 0);
	my $next = $cur;
	my $mode = $p->{mode} || 'set';
	if ($mode eq 'up') {
		$next = $cur + $value;
	} elsif ($mode eq 'down') {
		$next = $cur - $value;
	} else {
		$next = $value;
	}
	my $floor = (defined $p->{floor} && $p->{floor} ne '') ? int($p->{floor}) : 0;
	my $cap = (defined $p->{cap} && $p->{cap} ne '') ? int($p->{cap}) : 100;
	$floor = 0 if $floor < 0;
	$cap = 100 if $cap > 100;
	$cap = $floor if $cap < $floor;
	$next = $floor if $next < $floor;
	$next = $cap if $next > $cap;
	$client->execute(['mixer', 'volume', $next]);
}

sub _nowPlaying {
	my $client = shift;
	my $info = _trackInfo($client);
	return %$info;
}

sub _fill {
	my ($client, $text, $escape) = @_;
	$text = '' unless defined $text;
	return $text unless $text =~ /\{(?:player|title|artist|album|genre|playlist)\}/;
	my %map = _nowPlaying($client);
	$text =~ s/\{(player|title|artist|album|genre|playlist)\}/ $escape ? uri_escape_utf8($map{$1} || '') : ($map{$1} || '') /ge;
	return $text;
}

sub _httpCall {
	my ($client, $p, $done) = @_;
	my $url = _fill($client, $p->{url} || '', 1);
	my $method = uc($p->{method} || 'GET');
	$method = 'GET' unless $method eq 'POST';
	my $wait = int($p->{wait} || 0);
	$wait = 0 if $wait < 0;
	$wait = 30 if $wait > 30;
	my $called = 0;
	my $sent = 0;
	my $finish = sub {
		return if $called++;
		if ($sent && $wait > 0) {
			my $token = {};
			Slim::Utils::Timers::setTimer($token, time() + $wait, sub { $done->(); });
		} else {
			$done->();
		}
	};
	unless ($url =~ m{^https?://}i && length($url) < 2000 && $url !~ /[\s\r\n]/) {
		$log->warn('scene http rejected: bad address');
		$finish->();
		return;
	}
	my $ok = eval {
		require Slim::Networking::SimpleAsyncHTTP;
		my $http = Slim::Networking::SimpleAsyncHTTP->new($finish, $finish, { timeout => 5 });
		$sent = 1;
		if ($method eq 'POST') {
			my $body = _fill($client, $p->{body} || '', 0);
			if ($body =~ /^\s*[\[{]/) {
				$http->post($url, 'Content-Type' => 'application/json; charset=utf-8', $body);
			} elsif ($body ne '') {
				$http->post($url, $body);
			} else {
				$http->post($url);
			}
		} else {
			$http->get($url);
		}
		1;
	};
	if (!$ok) {
		$sent = 0;
		$log->warn('scene http failed: ' . $@);
		$finish->();
	}
}

sub _rememberPower {
	my $client = shift;
	return unless $client;
	my $id = $client->id;
	my $order = $prefs->get('powerOrder') || [];
	$order = [] unless ref $order eq 'ARRAY';
	$order = [ grep { $_ ne $id } @$order ];
	unshift @$order, $id;
	splice @$order, 32 if @$order > 32;
	$prefs->set('powerOrder', $order);
}

sub _powerNote {
	my $request = shift;
	my $client = $request->client() || return;
	return if _isGroup($client);
	my $id = $client->id;
	my $on = $client->power() ? 1 : 0;
	if (!$stateReady || !exists $powerOn{$id}) {
		$powerOn{$id} = $on;
		_rememberPower($client) if $on;
		return;
	}
	my $was = $powerOn{$id} ? 1 : 0;
	$powerOn{$id} = $on;
	return if $was == $on;
	if ($on) {
		_rememberPower($client);
		return;
	}
	_cancelStop($client);
	$playing{$id} = 0;
	_fireTrigger($client, 'off');
}

sub _scenes {
	my $list = $prefs->get('scenes') || [];
	return ref $list eq 'ARRAY' ? $list : [];
}

sub _sceneById {
	my $id = shift || '';
	for my $s (@{_scenes()}) {
		return $s if $s->{id} && $s->{id} eq $id;
	}
	return;
}

sub runUrl {
	my ($client, $url) = @_;
	return unless $client && defined $url;
	my ($id, $query) = $url =~ m{^scene://([^?\s#]+)(?:\?(.*))?$}i;
	return unless $id;
	$id = uri_unescape($id);
	my $use = $id;
	if ($query) {
		my %q;
		for my $pair (split /&/, $query) {
			my ($k, $v) = split /=/, $pair, 2;
			$q{$k} = uri_unescape($v // '');
		}
		if ($q{alt} && defined $q{from} && $q{from} =~ /^\d+$/) {
			my @lt = localtime;
			$use = $q{alt} if $lt[2] >= int($q{from});
		}
	}
	runScene($client, $use);
}

sub runScene {
	my ($client, $id) = @_;
	return unless $client && $id;
	my $now = Time::HiRes::time();
	my $key = $client->id . '|' . $id;
	if ($lastRun{$key} && ($now - $lastRun{$key}) < 0.4) {
		return;
	}
	$lastRun{$key} = $now;
	my $scene = _sceneById($id);
	return unless $scene;
	my $name = $scene->{name} || 'Scène';
	eval {
		$client->showBriefly({
			line => [ $name, '' ],
			jive => { type => 'popupplay', text => [ $name ] },
		}, 2);
	};
	my $steps = $scene->{steps};
	$steps = [] unless ref $steps eq 'ARRAY';
	_runSteps($client, $steps, 0, undef, $scene->{id});
}

sub _runSteps {
	my ($client, $steps, $i, $done, $sceneId) = @_;
	$steps = [] unless ref $steps eq 'ARRAY';
	if ($i >= @$steps) {
		$done->() if $done;
		return;
	}
	my $step = $steps->[$i] || {};
	my $called = 0;
	my $next = sub {
		return if $called++;
		_runSteps($client, $steps, $i + 1, $done, $sceneId);
	};
	my $mid = $step->{module} || '';
	# One level of branch. A pressed button still runs a branch.
	if ($mid eq 'if') {
		my $yes = 0;
		my $ok = eval { $yes = _condTrue($client, $step->{params} || {}); 1 };
		$yes = 0 unless $ok;
		my $branch = $yes ? $step->{then} : $step->{else};
		_runSteps($client, $branch, 0, $next, $sceneId);
		return;
	}
	if ($mid eq 'toggle') {
		my $params = $step->{params};
		$params = {} unless ref $params eq 'HASH';
		my $key = _toggleKey($params->{key}, $sceneId);
		my $state = _toggleGet($key);
		my $branch = ($state eq 'A') ? $step->{then} : $step->{else};
		_toggleSet($key, $state eq 'A' ? 'B' : 'A');
		_runSteps($client, $branch, 0, $next, $sceneId);
		return;
	}
	my $mod = $modules{$mid};
	if (!$mod) {
		$next->();
		return;
	}
	my $params = $step->{params};
	$params = {} unless ref $params eq 'HASH';
	my $ok = eval { $mod->{run}->($client, $params, $next); 1 };
	if (!$ok) {
		$log->error('scene step failed: ' . $@);
		$next->();
	}
}

sub _cleanRules {
	my $in = shift;
	$in = [] unless ref $in eq 'ARRAY';
	my @out;
	for my $r (@$in) {
		last if @out >= 12;
		next unless ref $r eq 'HASH';
		my $row = _cleanParams($r);
		next unless ($row->{cond} || '') ne '';
		$row->{not} = ($row->{not} && $row->{not} ne '0') ? '1' : '0';
		push @out, $row;
	}
	return \@out;
}

sub _condClient {
	my ($client, $p) = @_;
	$p = {} unless ref $p eq 'HASH';
	my $id = $p->{player} || '';
	if ($id ne '') {
		my $other = Slim::Player::Client::getClient($id);
		return $other if $other;
	}
	return $client;
}

sub _hhmm {
	my $raw = shift;
	$raw = '' unless defined $raw;
	$raw =~ s/^\s+|\s+$//g;
	if ($raw =~ /^(\d{1,2}):(\d{2})$/) {
		my $h = int($1);
		my $m = int($2);
		return undef if $h > 23 || $m > 59;
		return $h * 60 + $m;
	}
	return undef;
}

sub _playMode {
	my $client = shift;
	return '' unless $client;
	my $mode = eval { Slim::Player::Source::playmode($client) } || '';
	$mode = lc($mode);
	return 'play' if $mode eq 'play' || $mode eq 'playing';
	return 'pause' if $mode eq 'pause' || $mode eq 'paused';
	return 'stop';
}

sub _trackSource {
	my $url = shift || '';
	return 'spotify' if $url =~ /^spotify/i;
	return 'tidal' if $url =~ /^tidal/i;
	return 'qobuz' if $url =~ /^qobuz/i;
	return 'deezer' if $url =~ /^deezer/i;
	return 'youtube' if $url =~ /youtube|^ytm:|ytmusic/i;
	return 'airplay' if $url =~ /airplay|raop|shairport/i;
	return 'bluetooth' if $url =~ /bluetooth|^bt:|^a2dp/i;
	return 'file' if $url =~ /^file:/i || $url =~ m{^/};
	return 'radio' if $url =~ m{^https?:}i || $url =~ /radio/i;
	return 'other';
}

sub _subMode {
	my $id = shift || '';
	return '' if $id eq '';
	my $prefsBt = eval { preferences('plugin.bluetooth') };
	return '' unless $prefsBt;
	my $stored = eval { $prefsBt->get('sub_settings') } || {};
	return '' unless ref $stored eq 'HASH';
	my $row = $stored->{$id};
	$row = $stored->{lc $id} unless ref $row eq 'HASH';
	if (!ref $row) {
		for my $k (keys %$stored) {
			if (lc($k) eq lc($id)) {
				$row = $stored->{$k};
				last;
			}
		}
	}
	return '' unless ref $row eq 'HASH';
	my $mode = $row->{mode} || '';
	$mode = '' if ref $mode;
	return $mode;
}

sub _evalRule {
	my ($client, $p) = @_;
	$p = {} unless ref $p eq 'HASH';
	my $cond = $p->{cond} || '';
	my $target = _condClient($client, $p);
	my $yes = 0;
	if ($cond eq 'sun.down') {
		my $down = _sunIsDown();
		if (!defined $down) {
			$log->warn('scene sun position is not set');
			$yes = 0;
		} else {
			$yes = $down ? 1 : 0;
		}
	} elsif ($cond eq 'synced') {
		$yes = ($target && eval { $target->isSynced() }) ? 1 : 0;
	} elsif ($cond eq 'time.range') {
		my $from = _hhmm($p->{from});
		my $to = _hhmm($p->{to});
		if (defined $from && defined $to) {
			my @t = localtime();
			my $now = $t[2] * 60 + $t[1];
			if ($from <= $to) {
				$yes = ($now >= $from && $now < $to) ? 1 : 0;
			} else {
				# Overnight, e.g. 22:00-07:00
				$yes = ($now >= $from || $now < $to) ? 1 : 0;
			}
		}
	} elsif ($cond eq 'day') {
		my $days = $p->{days} || '';
		my $wday = (localtime())[6];
		my $iso = $wday == 0 ? 7 : $wday;
		$yes = 0;
		for my $bit (split /,/, $days) {
			$bit =~ s/^\s+|\s+$//g;
			$yes = 1 if $bit eq '' . $iso;
		}
	} elsif ($cond eq 'play.state') {
		my $want = $p->{state} || 'play';
		$yes = (_playMode($target) eq $want) ? 1 : 0;
	} elsif ($cond eq 'power') {
		my $on = ($target && $target->power()) ? 1 : 0;
		my $want = $p->{state} || 'on';
		$yes = ($want eq 'off') ? ($on ? 0 : 1) : $on;
	} elsif ($cond eq 'volume') {
		if ($target) {
			my $vol = eval { $target->volume() };
			$vol = 0 unless defined $vol;
			$vol = 0 + $vol;
			my $th = 0 + ($p->{value} || 0);
			my $cmp = $p->{cmp} || 'above';
			$yes = ($cmp eq 'below') ? ($vol < $th ? 1 : 0) : ($vol > $th ? 1 : 0);
		}
	} elsif ($cond eq 'track.contains') {
		my $info = _trackInfo($target);
		my $field = $p->{field} || 'title';
		$field = 'title' unless $field =~ /^(?:title|artist|genre|playlist)$/;
		$yes = _contains($info->{$field}, $p->{text}) ? 1 : 0;
	} elsif ($cond eq 'source') {
		my $info = _trackInfo($target);
		my $want = $p->{source} || '';
		my $got = _trackSource($info->{url} || '');
		$yes = ($want ne '' && $got eq $want) ? 1 : 0;
	} elsif ($cond eq 'sync.with') {
		my $other = Slim::Player::Client::getClient($p->{other} || '');
		if ($target && $other && lc($target->id) ne lc($other->id)) {
			my $ok = eval { $target->isSyncedWith($other) };
			if (!defined $ok) {
				my $ca = eval { $target->controller };
				my $cb = eval { $other->controller };
				$ok = ($ca && $cb && $ca == $cb) ? 1 : 0;
			}
			$yes = $ok ? 1 : 0;
		}
	} elsif ($cond eq 'toggle.state') {
		my $key = _toggleKey($p->{key}, '');
		my $want = ($p->{state} || 'A') eq 'B' ? 'B' : 'A';
		$yes = (_toggleGet($key) eq $want) ? 1 : 0;
	} elsif ($cond eq 'sub.mode') {
		my $mode = _subMode($p->{device} || '');
		my $want = $p->{mode} || '';
		$yes = ($want ne '' && $mode eq $want) ? 1 : 0;
	} elsif ($cond eq 'connected') {
		$yes = ($target && eval { $target->connected() }) ? 1 : 0;
		# A listed client without a connection flag still counts if it is present.
		$yes = 1 if !$yes && $target;
	}
	if ($p->{not} && $p->{not} ne '0') {
		$yes = $yes ? 0 : 1;
	}
	return $yes ? 1 : 0;
}

sub _evalRules {
	my ($client, $p) = @_;
	$p = {} unless ref $p eq 'HASH';
	my $rules = $p->{rules};
	if (ref $rules eq 'ARRAY' && @$rules) {
		my $join = ($p->{join} || 'and') eq 'or' ? 'or' : 'and';
		if ($join eq 'or') {
			for my $r (@$rules) {
				return 1 if _evalRule($client, $r);
			}
			return 0;
		}
		for my $r (@$rules) {
			return 0 unless _evalRule($client, $r);
		}
		return 1;
	}
	return _evalRule($client, $p);
}

sub _condTest {
	my $request = shift;
	my $client = $request->client;
	my $raw = $request->getParam('payload') || '';
	my $p;
	if ($raw) {
		$p = _jsonIn($raw);
	} else {
		$p = {
			cond   => $request->getParam('cond') || '',
			join   => $request->getParam('join') || '',
			from   => $request->getParam('from') || '',
			to     => $request->getParam('to') || '',
			days   => $request->getParam('days') || '',
			state  => $request->getParam('state') || '',
			cmp    => $request->getParam('cmp') || '',
			value  => $request->getParam('value') || '',
			field  => $request->getParam('field') || '',
			text   => $request->getParam('text') || '',
			source => $request->getParam('source') || '',
			other  => $request->getParam('other') || '',
			key    => $request->getParam('key') || '',
			device => $request->getParam('device') || '',
			mode   => $request->getParam('mode') || '',
			player => $request->getParam('player') || '',
			not    => $request->getParam('not') || '',
		};
		my $rules = $request->getParam('rules');
		if ($rules) {
			my $parsed = _jsonIn($rules);
			$p->{rules} = $parsed if ref $parsed eq 'ARRAY';
		}
	}
	$p = {} unless ref $p eq 'HASH';
	my $yes = 0;
	my $ok = eval { $yes = _evalRules($client, $p); 1 };
	if (!$ok) {
		$request->addResult('error', '' . $@);
		$yes = 0;
	}
	$request->addResult('match', $yes ? 1 : 0);
	$request->addResult('join', ($p->{join} || 'and') eq 'or' ? 'or' : 'and');
	my $rules = $p->{rules};
	$rules = [ $p ] unless ref $rules eq 'ARRAY' && @$rules;
	my $i = 0;
	for my $r (@$rules) {
		next unless ref $r eq 'HASH';
		my $one = 0;
		eval { $one = _evalRule($client, $r); 1 };
		$request->addResultLoop('item_loop', $i, 'cond', $r->{cond} || '');
		$request->addResultLoop('item_loop', $i, 'not', ($r->{not} && $r->{not} ne '0') ? 1 : 0);
		$request->addResultLoop('item_loop', $i, 'match', $one ? 1 : 0);
		$i++;
	}
	$request->addResult('count', $i);
	if ($client) {
		my $info = _trackInfo($client);
		$request->addResult('player', $client->name || $client->id);
		$request->addResult('playmode', _playMode($client));
		$request->addResult('power', $client->power() ? 1 : 0);
		$request->addResult('volume', 0 + (eval { $client->volume() } || 0));
		$request->addResult('source', _trackSource($info->{url} || ''));
		$request->addResult('title', $info->{title} || '');
		$request->addResult('synced', (eval { $client->isSynced() } ? 1 : 0));
	}
	$request->setStatusDone();
}

sub _condTrue {
	my ($client, $p) = @_;
	return _evalRules($client, $p);
}

sub _playlist {
	my $request = shift;
	my $item = $request->getParam('_item') || '';
	if ($item =~ /^scene:/i && $request->client) {
		runUrl($request->client, $item);
		$request->setStatusDone();
		return;
	}
	my $verb = $request->getRequest(1) || '';
	my $orig = $origPlaylist{$verb};
	return $orig->($request) if $orig;
	$request->setStatusBadDispatch();
}

sub _button {
	my $request = shift;
	my $client = $request->client;
	my $button = $request->getParam('_buttoncode') || '';
	if ($client && $button =~ /^(?:preset_|playPreset_)(\d+)/i) {
		my $n = $1 - 1;
		my $presets = eval { $serverPrefs->client($client)->get('presets') } || [];
		my $p = (ref $presets eq 'ARRAY' && $presets->[$n]) ? $presets->[$n] : {};
		my $url = $p->{URL} || $p->{url} || '';
		if ($url =~ /^scene:/i) {
			runUrl($client, $url);
			$request->setStatusDone();
			return;
		}
	}
	return $origButton->($request) if $origButton;
	$request->setStatusBadDispatch();
}

sub _runCmd {
	my $request = shift;
	my $client = $request->client;
	my $id = $request->getParam('_id') || $request->getParam('id') || '';
	if (!$client || !$id) {
		$request->setStatusBadParams();
		return;
	}
	runScene($client, $id);
	$request->setStatusDone();
}

sub _lists {
	my $list = $prefs->get('lists') || [];
	return ref $list eq 'ARRAY' ? $list : [];
}

sub _listById {
	my $id = shift || '';
	return unless $id;
	for my $row (@{_lists()}) {
		return $row if $row && ($row->{id} || '') eq $id;
	}
	return;
}

sub _cleanList {
	my $raw = shift;
	return unless ref $raw eq 'HASH';
	my $name = $raw->{name};
	$name = 'Liste' unless defined $name && $name =~ /\S/;
	$name =~ s/^\s+|\s+$//g;
	$name =~ s/[\r\n\t]+/ /g;
	$name = substr($name, 0, 80);
	my $id = $raw->{id} || '';
	$id = substr(md5_hex(rand() . time()), 0, 10) unless $id =~ /^[A-Za-z0-9_-]{4,40}$/;
	my $reset = int($raw->{reset} || 0);
	$reset = 0 if $reset < 0;
	$reset = 10080 if $reset > 10080;
	my @items;
	my $in = ref $raw->{items} eq 'ARRAY' ? $raw->{items} : [];
	for my $it (@$in) {
		last if @items >= 40;
		my $fid = ref $it eq 'HASH' ? ($it->{id} || '') : $it;
		next unless defined $fid;
		$fid =~ s/^\s+|\s+$//g;
		next if $fid eq '' || length($fid) > 80;
		next if $fid =~ /[^A-Za-z0-9_.:-]/;
		push @items, $fid;
	}
	return { id => $id, name => $name, reset => $reset, items => \@items };
}

sub _listsQuery {
	my $request = shift;
	my $i = 0;
	for my $row (@{_lists()}) {
		next unless $row && $row->{id};
		my $items = ref $row->{items} eq 'ARRAY' ? $row->{items} : [];
		$request->addResultLoop('item_loop', $i, 'id', $row->{id});
		$request->addResultLoop('item_loop', $i, 'name', $row->{name} || '');
		$request->addResultLoop('item_loop', $i, 'reset', 0 + ($row->{reset} || 0));
		$request->addResultLoop('item_loop', $i, 'count', scalar @$items);
		$request->addResultLoop('item_loop', $i, 'payload', _jsonOut($row));
		$i++;
	}
	$request->addResult('count', $i);
	$request->setStatusDone();
}

sub _listsSave {
	my $request = shift;
	my $raw = $request->getParam('payload') || '';
	my $data = _jsonIn($raw);
	my $row = _cleanList($data);
	if (!$row) {
		$request->setStatusBadParams();
		return;
	}
	my $list = [ @{_lists()} ];
	my $found = 0;
	for my $i (0 .. $#$list) {
		if (($list->[$i]{id} || '') eq $row->{id}) {
			$list->[$i] = $row;
			$found = 1;
			last;
		}
	}
	push @$list, $row unless $found;
	splice @$list, 0, @$list - 30 if @$list > 30;
	$prefs->set('lists', $list);
	$request->addResult('id', $row->{id});
	$request->setStatusDone();
}

sub _listsDelete {
	my $request = shift;
	my $id = $request->getParam('id') || '';
	my $list = [ grep { ($_->{id} || '') ne $id } @{_lists()} ];
	$prefs->set('lists', $list);
	my $cursors = $prefs->get('cursors') || [];
	$cursors = [] unless ref $cursors eq 'ARRAY';
	$cursors = [ grep { ref $_ eq 'HASH' && ($_->{list} || '') ne $id } @$cursors ];
	$prefs->set('cursors', $cursors);
	$request->setStatusDone();
}

sub _cursorGet {
	my ($player, $listId) = @_;
	my $rows = $prefs->get('cursors') || [];
	return unless ref $rows eq 'ARRAY';
	for my $row (@$rows) {
		next unless ref $row eq 'HASH';
		return $row if ($row->{player} || '') eq $player && ($row->{list} || '') eq $listId;
	}
	return;
}

sub _cursorPut {
	my ($player, $listId, $index, $when) = @_;
	return unless $player && $listId;
	my $rows = $prefs->get('cursors') || [];
	$rows = [] unless ref $rows eq 'ARRAY';
	my $found = 0;
	for my $row (@$rows) {
		next unless ref $row eq 'HASH';
		if (($row->{player} || '') eq $player && ($row->{list} || '') eq $listId) {
			$row->{i} = $index;
			$row->{t} = $when;
			$found = 1;
			last;
		}
	}
	push @$rows, { player => $player, list => $listId, i => $index, t => $when } unless $found;
	splice @$rows, 0, @$rows - 400 if @$rows > 400;
	$prefs->set('cursors', $rows);
}

# First press, or a press after the reset delay, starts again.
# next starts at the first item, prev at the last, random anywhere.
sub _pickIndex {
	my ($n, $mode, $fresh, $prev) = @_;
	return -1 if $n < 1;
	$mode = 'next' unless $mode && ($mode eq 'prev' || $mode eq 'random');
	if ($fresh || !defined $prev || $prev < 0 || $prev >= $n) {
		return $n - 1 if $mode eq 'prev';
		return int(rand($n)) if $mode eq 'random';
		return 0;
	}
	if ($mode eq 'prev') {
		return $prev == 0 ? $n - 1 : $prev - 1;
	}
	if ($mode eq 'random') {
		return 0 if $n < 2;
		my $idx = $prev;
		my $guard = 0;
		while ($idx == $prev && $guard < 12) {
			$idx = int(rand($n));
			$guard++;
		}
		return $idx;
	}
	return ($prev + 1 >= $n) ? 0 : $prev + 1;
}

sub _favoriteName {
	my $id = shift || '';
	return '' unless $id;
	my $q = eval { Slim::Control::Request::executeRequest(undef, ['favorites', 'items', 0, 500]) };
	return '' unless $q;
	my $count = $q->getResult('count') || 0;
	my $loop = 'loop_loop';
	$loop = 'item_loop' if $count && !defined $q->getResultLoop($loop, 0, 'id');
	for my $i (0 .. $count - 1) {
		my $fid = $q->getResultLoop($loop, $i, 'id') || '';
		next unless $fid eq $id;
		return $q->getResultLoop($loop, $i, 'name') || $q->getResultLoop($loop, $i, 'title') || '';
	}
	return '';
}

sub _showLine {
	my ($client, $text, $sub) = @_;
	return unless $client && $text;
	eval {
		$client->showBriefly({
			line => [ $text, $sub || '' ],
			jive => { type => 'popupplay', text => [ $text ] },
		}, 4);
	};
}

sub _playPick {
	my ($client, $p, $done) = @_;
	$p = {} unless ref $p eq 'HASH';
	if (!$client) {
		$done->() if $done;
		return;
	}
	my $list = _listById($p->{list});
	if (!$list) {
		_showLine($client, 'Liste inconnue', '');
		$done->() if $done;
		return;
	}
	my $items = ref $list->{items} eq 'ARRAY' ? $list->{items} : [];
	my $n = @$items;
	if ($n < 1) {
		_showLine($client, 'Liste vide', $list->{name} || '');
		$done->() if $done;
		return;
	}
	my $cur = _cursorGet($client->id, $list->{id});
	my $now = time();
	my $fresh = 1;
	my $prev = -1;
	if ($cur && defined $cur->{i} && $cur->{i} =~ /^-?\d+$/) {
		$prev = int($cur->{i});
		$fresh = 0;
		my $reset = int($list->{reset} || 0);
		if ($reset > 0 && defined $cur->{t} && ($now - int($cur->{t})) >= $reset * 60) {
			$fresh = 1;
			$prev = -1;
		}
	}
	my $idx = _pickIndex($n, $p->{mode}, $fresh, $prev);
	$idx = 0 if $idx < 0 || $idx >= $n;
	_cursorPut($client->id, $list->{id}, $idx, $now);
	my $fid = $items->[$idx] || '';
	eval { $client->execute(['favorites', 'playlist', 'play', 'item_id:' . $fid]) if $fid; };
	my $name = _favoriteName($fid) || $fid || 'Favori';
	_showLine($client, $name, $list->{name} || '');
	$done->() if $done;
}

sub _cleanParams {
	my $raw = shift;
	my %out;
	return \%out unless ref $raw eq 'HASH';
	for my $k (keys %$raw) {
		next unless $k =~ /^[a-z][a-z0-9]*$/;
		my $v = $raw->{$k};
		if ($k eq 'rules' && ref $v eq 'ARRAY') {
			$out{$k} = _cleanRules($v);
			next;
		}
		next if ref $v;
		$v = '' unless defined $v;
		$v = substr($v, 0, 2000);
		$out{$k} = $v;
	}
	return \%out;
}

sub _cleanScene {
	my $raw = shift;
	return unless ref $raw eq 'HASH';
	my $name = $raw->{name};
	$name = 'Automatisation' unless defined $name && $name =~ /\S/;
	$name =~ s/^\s+|\s+$//g;
	$name = substr($name, 0, 80);
	my $desc = $raw->{desc};
	$desc = '' unless defined $desc;
	$desc =~ s/^\s+|\s+$//g;
	$desc =~ s/[\r\n\t]+/ /g;
	$desc = substr($desc, 0, 200);
	my $id = $raw->{id} || '';
	$id = substr(md5_hex(rand() . time()), 0, 10) unless $id =~ /^[A-Za-z0-9_-]{4,40}$/;
	return { id => $id, name => $name, desc => $desc, steps => _cleanSteps($raw->{steps}, 0) };
}

sub _cleanSteps {
	my ($in, $depth) = @_;
	$depth ||= 0;
	$in = [] unless ref $in eq 'ARRAY';
	my @steps;
	my $max = $depth ? 12 : 20;
	for my $step (@$in) {
		last if @steps >= $max;
		next unless ref $step eq 'HASH';
		my $mid = $step->{module} || '';
		next unless $modules{$mid};
		my $hasBranches = ($mid eq 'if' || $mid eq 'toggle' || ($modules{$mid} && $modules{$mid}{branches}));
		next if $depth && $hasBranches;
		my $row = { module => $mid, params => _cleanParams($step->{params}) };
		if ($hasBranches) {
			$row->{then} = _cleanSteps($step->{then}, 1);
			$row->{else} = _cleanSteps($step->{else}, 1);
		}
		push @steps, $row;
	}
	return \@steps;
}

sub _save {
	my $request = shift;
	my $raw = $request->getParam('payload') || '';
	my $data = _jsonIn($raw);
	my $scene = _cleanScene($data);
	if (!$scene) {
		$request->setStatusBadParams();
		return;
	}
	my $list = [ @{_scenes()} ];
	my $found = 0;
	for my $i (0 .. $#$list) {
		if ($list->[$i]{id} eq $scene->{id}) {
			$list->[$i] = $scene;
			$found = 1;
			last;
		}
	}
	push @$list, $scene unless $found;
	splice @$list, 0, @$list - 50 if @$list > 50;
	$prefs->set('scenes', $list);
	$request->addResult('id', $scene->{id});
	$request->setStatusDone();
}

sub _delete {
	my $request = shift;
	my $id = $request->getParam('id') || '';
	my $list = [ grep { ($_->{id} || '') ne $id } @{_scenes()} ];
	$prefs->set('scenes', $list);
	my $clocks = [ grep { ($_->{scene} || '') ne $id && ($_->{alt} || '') ne $id } @{_clockList()} ];
	$prefs->set('clocks', $clocks);
	my $triggers = [ grep { ($_->{scene} || '') ne $id } @{_triggerList()} ];
	$prefs->set('triggers', $triggers);
	if ($id) {
		my $toggles = { %{_toggleHash()} };
		delete $toggles->{$id};
		$prefs->set('toggles', $toggles);
	}
	$request->setStatusDone();
}

sub _items {
	my $request = shift;
	my $list = _scenes();
	my $i = 0;
	for my $s (@$list) {
		$request->addResultLoop('item_loop', $i, 'id', $s->{id});
		$request->addResultLoop('item_loop', $i, 'name', $s->{name} || '');
		$request->addResultLoop('item_loop', $i, 'payload', _jsonOut($s));
		$i++;
	}
	$request->addResult('count', $i);
	$request->setStatusDone();
}

sub _modulesQuery {
	my $request = shift;
	my $i = 0;
	for my $id (sort keys %modules) {
		my $m = $modules{$id};
		$request->addResultLoop('item_loop', $i, 'id', $id);
		$request->addResultLoop('item_loop', $i, 'title', $m->{title} || $id);
		$request->addResultLoop('item_loop', $i, 'group', $m->{group} || '');
		$request->addResultLoop('item_loop', $i, 'desc', $m->{desc} || '');
		$request->addResultLoop('item_loop', $i, 'params', _jsonOut($m->{params} || []));
		$request->addResultLoop('item_loop', $i, 'branches', _jsonOut($m->{branches} || []));
		$i++;
	}
	$request->addResult('count', $i);
	$request->setStatusDone();
}

sub _players {
	my $request = shift;
	my @all = _realClients();
	for my $c (Slim::Player::Client::clients()) {
		next unless $c && _isGroup($c);
		push @all, $c;
	}
	my $i = 0;
	for my $c (sort { ($a->name || '') cmp ($b->name || '') } @all) {
		$request->addResultLoop('item_loop', $i, 'id', $c->id);
		$request->addResultLoop('item_loop', $i, 'name', $c->name || $c->id);
		$request->addResultLoop('item_loop', $i, 'group', _isGroup($c) ? 1 : 0);
		$i++;
	}
	$request->addResult('count', $i);
	$request->setStatusDone();
}

sub _favorites {
	my $request = shift;
	my $q = eval { Slim::Control::Request::executeRequest(undef, ['favorites', 'items', 0, 500]) };
	my $count = ($q && $q->getResult('count')) || 0;
	my $loop = 'loop_loop';
	if ($count && $q && !defined $q->getResultLoop($loop, 0, 'id')) {
		$loop = 'item_loop';
	}
	my $n = 0;
	for my $i (0 .. $count - 1) {
		next unless $q;
		my $id = $q->getResultLoop($loop, $i, 'id');
		my $name = $q->getResultLoop($loop, $i, 'name') || $q->getResultLoop($loop, $i, 'title');
		next unless $id && $name;
		$request->addResultLoop('item_loop', $n, 'id', $id);
		$request->addResultLoop('item_loop', $n, 'name', $name);
		$n++;
	}
	$request->addResult('count', $n);
	$request->setStatusDone();
}

sub _menu {
	my $request = shift;
	my $list = _scenes();
	my $i = 0;
	for my $s (@$list) {
		$request->setResultLoopHash('item_loop', $i, {
			text    => $s->{name} || 'Scène',
			actions => {
				go => {
					cmd => ['scenes', 'run', $s->{id}],
				},
			},
		});
		$i++;
	}
	$request->addResult('count', $i);
	$request->addResult('offset', 0);
	$request->setStatusDone();
}

sub _clockList {
	my $list = $prefs->get('clocks') || [];
	return ref $list eq 'ARRAY' ? $list : [];
}

sub _clocksQuery {
	my $request = shift;
	my $i = 0;
	for my $c (@{_clockList()}) {
		$request->addResultLoop('item_loop', $i, 'id', $c->{id} || '');
		$request->addResultLoop('item_loop', $i, 'hour', 0 + ($c->{hour} || 0));
		$request->addResultLoop('item_loop', $i, 'minute', 0 + ($c->{minute} || 0));
		$request->addResultLoop('item_loop', $i, 'scene', $c->{scene} || '');
		$request->addResultLoop('item_loop', $i, 'player', $c->{player} || '');
		$i++;
	}
	$request->addResult('count', $i);
	$request->setStatusDone();
}

sub _clocksSet {
	my $request = shift;
	my $raw = $request->getParam('payload') || '[]';
	my $data = _jsonIn($raw);
	$data = [] unless ref $data eq 'ARRAY';
	my @out;
	for my $c (@$data) {
		last if @out >= 20;
		next unless ref $c eq 'HASH';
		my $scene = $c->{scene} || '';
		next unless _sceneById($scene);
		my $hour = int($c->{hour} || 0);
		my $minute = int($c->{minute} || 0);
		$hour = 0 if $hour < 0 || $hour > 23;
		$minute = 0 if $minute < 0 || $minute > 59;
		my $id = $c->{id} || '';
		$id = substr(md5_hex(rand() . time() . $hour), 0, 8) unless $id =~ /^[A-Za-z0-9_-]{4,40}$/;
		push @out, {
			id     => $id,
			hour   => $hour,
			minute => $minute,
			scene  => $scene,
			player => $c->{player} || '',
		};
	}
	$prefs->set('clocks', \@out);
	$request->setStatusDone();
}

sub _armClock {
	Slim::Utils::Timers::killTimers($clockToken, \&_clockTick);
	Slim::Utils::Timers::setTimer($clockToken, time() + 20, \&_clockTick);
}

sub _clockTick {
	_armClock();
	my @lt = localtime;
	my ($min, $hour, $mday, $mon, $year) = @lt[1, 2, 3, 4, 5];
	my $stamp = sprintf('%04d%02d%02d%02d%02d', $year + 1900, $mon + 1, $mday, $hour, $min);
	my $last = $prefs->get('clockLast') || {};
	$last = {} unless ref $last eq 'HASH';
	my $changed = 0;
	for my $c (@{_clockList()}) {
		next unless int($c->{hour}) == $hour && int($c->{minute}) == $min;
		my $key = $c->{id} || $c->{scene};
		next if ($last->{$key} || '') eq $stamp;
		my $player = Slim::Player::Client::getClient($c->{player} || '');
		if (!$player) {
			($player) = _realClients();
		}
		next unless $player;
		$last->{$key} = $stamp;
		$changed = 1;
		runScene($player, $c->{scene});
	}
	$prefs->set('clockLast', $last) if $changed;
}

sub _triggerList {
	my $list = $prefs->get('triggers') || [];
	return ref $list eq 'ARRAY' ? $list : [];
}

sub _doorsQuery {
	my $request = shift;
	my $i = 0;
	for my $t (@{_triggerList()}) {
		$request->addResultLoop('item_loop', $i, 'id', $t->{id} || '');
		$request->addResultLoop('item_loop', $i, 'type', $t->{type} || '');
		$request->addResultLoop('item_loop', $i, 'hour', 0);
		$request->addResultLoop('item_loop', $i, 'minute', 0);
		$request->addResultLoop('item_loop', $i, 'scene', $t->{scene} || '');
		$request->addResultLoop('item_loop', $i, 'player', $t->{player} || '');
		$request->addResultLoop('item_loop', $i, 'field', $t->{field} || '');
		$request->addResultLoop('item_loop', $i, 'text', $t->{text} || '');
		$i++;
	}
	for my $c (@{_clockList()}) {
		$request->addResultLoop('item_loop', $i, 'id', $c->{id} || '');
		$request->addResultLoop('item_loop', $i, 'type', 'time');
		$request->addResultLoop('item_loop', $i, 'hour', 0 + ($c->{hour} || 0));
		$request->addResultLoop('item_loop', $i, 'minute', 0 + ($c->{minute} || 0));
		$request->addResultLoop('item_loop', $i, 'scene', $c->{scene} || '');
		$request->addResultLoop('item_loop', $i, 'player', $c->{player} || '');
		$request->addResultLoop('item_loop', $i, 'field', '');
		$request->addResultLoop('item_loop', $i, 'text', '');
		$i++;
	}
	$request->addResult('count', $i);
	$request->addResult('lat', '' . ($prefs->get('sunLat') || ''));
	$request->addResult('lon', '' . ($prefs->get('sunLon') || ''));
	$request->setStatusDone();
}

sub _coord {
	my ($raw, $limit) = @_;
	$raw = '' unless defined $raw;
	$raw =~ s/,/./g;
	$raw =~ s/^\s+|\s+$//g;
	return '' if $raw eq '';
	return '' unless $raw =~ /^-?\d+(?:\.\d+)?$/;
	my $n = 0 + $raw;
	return '' if $n < -$limit || $n > $limit;
	return '' . $n;
}

sub _doorPlayer {
	my $raw = shift || '';
	$raw =~ s/^\s+|\s+$//g;
	$raw = substr($raw, 0, 80);
	return '' if $raw =~ /[\r\n\t]/;
	return $raw;
}

sub _doorsSet {
	my $request = shift;
	my $raw = $request->getParam('payload') || '{}';
	my $data = _jsonIn($raw);
	my $rows = [];
	my $lat = $prefs->get('sunLat') || '';
	my $lon = $prefs->get('sunLon') || '';
	if (ref $data eq 'ARRAY') {
		$rows = $data;
	} elsif (ref $data eq 'HASH') {
		$rows = $data->{doors} if ref $data->{doors} eq 'ARRAY';
		$rows = [] unless ref $rows eq 'ARRAY';
		$lat = _coord($data->{lat}, 90) if exists $data->{lat};
		$lon = _coord($data->{lon}, 180) if exists $data->{lon};
	}
	my @clocks;
	my @triggers;
	my %event = map { $_ => 1 } qw(play stop off join leave track);
	my %trackField = map { $_ => 1 } qw(title artist genre playlist);
	for my $row (@$rows) {
		next unless ref $row eq 'HASH';
		my $scene = $row->{scene} || '';
		next unless _sceneById($scene);
		my $type = $row->{type} || 'time';
		my $player = _doorPlayer($row->{player});
		my $id = $row->{id} || '';
		$id = substr(md5_hex(rand() . time() . $type), 0, 8) unless $id =~ /^[A-Za-z0-9_-]{4,40}$/;
		if ($type eq 'time') {
			next if @clocks >= 20;
			my $hour = int($row->{hour} || 0);
			my $minute = int($row->{minute} || 0);
			$hour = 0 if $hour < 0 || $hour > 23;
			$minute = 0 if $minute < 0 || $minute > 59;
			push @clocks, {
				id     => $id,
				hour   => $hour,
				minute => $minute,
				scene  => $scene,
				player => $player,
			};
		} elsif ($type eq 'track') {
			next if @triggers >= 40;
			my $field = $row->{field} || 'title';
			$field = 'title' unless $trackField{$field};
			my $text = $row->{text};
			$text = '' unless defined $text;
			$text =~ s/^\s+|\s+$//g;
			$text =~ s/[\r\n\t]+/ /g;
			$text = substr($text, 0, 200);
			push @triggers, {
				id     => $id,
				type   => 'track',
				scene  => $scene,
				player => $player,
				field  => $field,
				text   => $text,
			};
		} elsif ($event{$type}) {
			next if @triggers >= 40;
			push @triggers, {
				id     => $id,
				type   => $type,
				scene  => $scene,
				player => $player,
			};
		}
	}
	$prefs->set('clocks', \@clocks);
	$prefs->set('triggers', \@triggers);
	$prefs->set('sunLat', $lat);
	$prefs->set('sunLon', $lon);
	$request->setStatusDone();
}

sub _notify {
	my ($client, $text, $seconds) = @_;
	$text = '' unless defined $text;
	$text =~ s/[\r\n]+/ — /g;
	$text =~ s/\s+/ /g;
	$text =~ s/^\s+|\s+$//g;
	$text = 'Prête' if $text eq '';
	$text = substr($text, 0, 200);
	$seconds = 5 unless $seconds && $seconds > 0;
	if ($client) {
		eval {
			$client->showBriefly({
				line => [ $text, $client->name || '' ],
				jive => { type => 'popupplay', text => [ $text ] },
			}, $seconds);
		};
	}
	eval {
		my @cmd = ('material-skin', 'send-notif', 'type:info', 'msg:' . $text, 'timeout:' . $seconds);
		push @cmd, 'client:' . $client->id if $client;
		Slim::Control::Request::executeRequest(undef, \@cmd);
		1;
	};
}

sub _toggleHash {
	my $h = $prefs->get('toggles');
	return (ref $h eq 'HASH') ? $h : {};
}

sub _toggleKey {
	my ($raw, $sceneId) = @_;
	$raw = '' unless defined $raw;
	$raw =~ s/^\s+|\s+$//g;
	if ($raw ne '') {
		return $raw if $raw =~ /^[A-Za-z0-9_-]{1,40}$/;
		return 'k' . substr(md5_hex('scenes-toggle|' . $raw), 0, 12);
	}
	return $sceneId if $sceneId && $sceneId =~ /^[A-Za-z0-9_-]{1,40}$/;
	return 'default';
}

sub _toggleGet {
	my $key = shift || return 'A';
	my $state = _toggleHash()->{$key} || 'A';
	return $state eq 'B' ? 'B' : 'A';
}

sub _toggleSet {
	my ($key, $state) = @_;
	return unless $key;
	my $h = { %{_toggleHash()} };
	if ($state eq '') {
		delete $h->{$key};
	} else {
		$h->{$key} = $state eq 'B' ? 'B' : 'A';
	}
	$prefs->set('toggles', $h);
}

sub _togglesQuery {
	my $request = shift;
	my $h = _toggleHash();
	my $i = 0;
	for my $key (sort keys %$h) {
		$request->addResultLoop('item_loop', $i, 'key', $key);
		$request->addResultLoop('item_loop', $i, 'state', _toggleGet($key));
		$i++;
	}
	$request->addResult('count', $i);
	$request->setStatusDone();
}

sub _toggleCmd {
	my $request = shift;
	my $key = _toggleKey($request->getParam('key') || $request->getParam('_key') || '', '');
	my $state = $request->getParam('state') || $request->getParam('_state') || '';
	my $flip = $request->getParam('flip') || '';
	my $reset = $request->getParam('reset') || '';
	if ($reset && "$reset" ne '0') {
		$state = 'A';
		_toggleSet($key, $state);
	} elsif ($flip && "$flip" ne '0') {
		$state = _toggleGet($key) eq 'A' ? 'B' : 'A';
		_toggleSet($key, $state);
	} elsif ($state eq 'A' || $state eq 'B') {
		_toggleSet($key, $state);
	} else {
		$state = _toggleGet($key);
	}
	$request->addResult('key', $key);
	$request->addResult('state', $state);
	$request->setStatusDone();
}

sub _plain {
	my $v = shift;
	return '' unless defined $v;
	return $v unless ref $v;
	if (eval { $v->can('name') }) {
		my $n = eval { $v->name };
		return $n if defined $n && !ref $n;
	}
	if (eval { $v->can('title') }) {
		my $n = eval { $v->title };
		return $n if defined $n && !ref $n;
	}
	return '';
}

sub _trackInfo {
	my $client = shift;
	my %map = (
		player   => '',
		title    => '',
		artist   => '',
		album    => '',
		genre    => '',
		playlist => '',
		url      => '',
	);
	return \%map unless $client;
	$map{player} = $client->name || '';
	my $song = eval { Slim::Player::Source::playingSong($client) };
	my $track = $song && eval { $song->currentTrack };
	$track = eval { Slim::Player::Playlist::track($client) } unless $track;
	my $url = $track && eval { $track->url };
	$map{url} = $url || '';
	eval { require Slim::Music::Info; 1 };
	if ($song) {
		$map{title}  ||= _plain(eval { $song->pluginData('title') });
		$map{artist} ||= _plain(eval { $song->pluginData('artist') });
		$map{album}  ||= _plain(eval { $song->pluginData('album') });
		$map{genre}  ||= _plain(eval { $song->pluginData('genre') });
	}
	$map{title}  = _plain(eval { $track->title }) || $map{title} if $track && !$map{title};
	if ($track && !$map{artist}) {
		$map{artist} = _plain(eval { $track->artistName }) || _plain(eval { $track->artist }) || $map{artist};
	}
	$map{album}  = _plain(eval { $track->album }) || $map{album} if $track && !$map{album};
	if ($url) {
		$map{title}  ||= eval { Slim::Music::Info::title($url) }  || '';
		$map{artist} ||= eval { Slim::Music::Info::artist($url) } || '';
		$map{album}  ||= eval { Slim::Music::Info::album($url) }  || '';
		$map{genre}  ||= eval { Slim::Music::Info::genre($url) }  || '';
	}
	if ($map{title} && !$map{artist}) {
		if ($map{title} =~ /^(.+?) par (.+?) de (.+)$/) {
			$map{title} = $1;
			$map{artist} = $2;
			$map{album} ||= $3;
		} elsif ($map{title} =~ /^(.+?) by (.+?) from (.+)$/i) {
			$map{title} = $1;
			$map{artist} = $2;
			$map{album} ||= $3;
		}
	}
	if (!$map{genre} && $track) {
		$map{genre} = _plain(eval { $track->genre });
		if (!$map{genre}) {
			my $gs = eval { $track->genres };
			if ($gs && eval { $gs->can('all') }) {
				$map{genre} = join(', ', grep { $_ ne '' } map { _plain($_) } $gs->all);
			}
		}
	}
	if (!$map{genre} && $song) {
		$map{genre} = eval { $song->pluginData('genre') } || '';
		$map{genre} = '' if ref $map{genre};
	}
	my $cpl = eval { $client->currentPlaylist() };
	if ($cpl) {
		if (ref $cpl) {
			$map{playlist} = _plain($cpl);
			if (!$map{playlist}) {
				my $purl = eval { $cpl->url } || '';
				$map{playlist} = eval { Slim::Music::Info::title($purl) } || '' if $purl;
			}
		} else {
			$map{playlist} = eval { Slim::Music::Info::title($cpl) } || $cpl;
		}
	}
	if (!$map{playlist}) {
		my $pname = eval { $client->currentPlaylistName() };
		$map{playlist} = $pname if defined $pname && !ref $pname;
	}
	for my $k (qw(title artist album genre playlist player url)) {
		$map{$k} = '' unless defined $map{$k} && !ref $map{$k};
		$map{$k} =~ s/\s+/ /g;
		$map{$k} =~ s/^\s+|\s+$//g;
	}
	return \%map;
}

sub _contains {
	my ($hay, $needle) = @_;
	return 0 unless defined $hay && defined $needle;
	$needle =~ s/^\s+|\s+$//g;
	return 0 if $needle eq '';
	# lc is enough for the usual Latin letters in titles and genres.
	return index(lc($hay), lc($needle)) >= 0 ? 1 : 0;
}

my %trackFired;
my %trackRetry;

sub _fireTrackTriggers {
	my ($client, $retry) = @_;
	return unless $client;
	return if _isGroup($client);
	my $info = _trackInfo($client);
	if (!$retry && !$info->{title} && !$info->{artist} && ($info->{url} || $client->isPlaying())) {
		my $token = $trackRetry{$client->id} ||= { id => $client->id };
		Slim::Utils::Timers::killTimers($token, \&_retryTrackTriggers);
		Slim::Utils::Timers::setTimer($token, Time::HiRes::time() + 0.6, \&_retryTrackTriggers);
	}
	my $identity = $info->{url} || join('|', $info->{title}, $info->{artist});
	for my $t (@{_triggerList()}) {
		next unless ($t->{type} || '') eq 'track';
		my $pid = $t->{player} || '';
		next if $pid && lc($pid) ne lc($client->id);
		next unless $t->{scene};
		my $field = $t->{field} || 'title';
		$field = 'title' unless $field =~ /^(?:title|artist|genre|playlist)$/;
		next unless _contains($info->{$field}, $t->{text});
		my $tid = $t->{id} || $t->{scene};
		my $stamp = $client->id . '|' . $tid;
		if ($identity ne '' && ($trackFired{$stamp} || '') eq $identity) {
			next;
		}
		$trackFired{$stamp} = $identity if $identity ne '';
		my $scene = _sceneById($t->{scene});
		my $name = ($scene && $scene->{name}) || 'Automatisation';
		my $line = $info->{title} || '';
		$line .= ' — ' . $info->{artist} if $info->{artist};
		_notify($client, $line ne '' ? "$name — $line" : $name, 5);
		runScene($client, $t->{scene});
	}
}

sub _retryTrackTriggers {
	my $token = shift;
	return unless $token && $token->{id};
	my $client = Slim::Player::Client::getClient($token->{id});
	return unless $client;
	_fireTrackTriggers($client, 1);
}

sub _nowQuery {
	my $request = shift;
	my $client = $request->client;
	if (!$client) {
		$request->setStatusBadParams();
		return;
	}
	my $info = _trackInfo($client);
	for my $k (qw(title artist album genre playlist url player)) {
		$request->addResult($k, $info->{$k} || '');
	}
	$request->setStatusDone();
}

sub _trackTest {
	my $request = shift;
	my $client = $request->client;
	if (!$client) {
		$request->setStatusBadParams();
		return;
	}
	my $field = $request->getParam('field') || 'title';
	$field = 'title' unless $field =~ /^(?:title|artist|genre|playlist)$/;
	my $text = $request->getParam('text');
	$text = '' unless defined $text;
	my $info = _trackInfo($client);
	$request->addResult('field', $field);
	$request->addResult('text', $text);
	$request->addResult('value', $info->{$field} || '');
	$request->addResult('match', _contains($info->{$field}, $text) ? 1 : 0);
	for my $k (qw(title artist album genre playlist url player)) {
		$request->addResult($k, $info->{$k} || '');
	}
	$request->setStatusDone();
}

sub _seedPlayerState {
	$stateReady = 1;
	for my $c (_realClients()) {
		$playing{$c->id} = $c->isPlaying() ? 1 : 0;
		$synced{$c->id} = eval { $c->isSynced() } ? 1 : 0;
		$powerOn{$c->id} = $c->power() ? 1 : 0;
	}
}

sub _fireTrigger {
	my ($client, $type) = @_;
	return unless $client && $type;
	return if _isGroup($client);
	my $key = $client->id . '|' . $type;
	my $now = time();
	return if $arm{$key} && $arm{$key} > $now;
	$arm{$key} = $now + 3;
	for my $t (@{_triggerList()}) {
		next unless ($t->{type} || '') eq $type;
		my $pid = $t->{player} || '';
		next if $pid && lc($pid) ne lc($client->id);
		next unless $t->{scene};
		runScene($client, $t->{scene});
	}
}

sub _scheduleStop {
	my $client = shift;
	return unless $client;
	my $id = $client->id;
	my $token = $stopToken{$id} ||= { id => $id };
	Slim::Utils::Timers::killTimers($token, \&_emitStop);
	Slim::Utils::Timers::setTimer($token, time() + 1, \&_emitStop);
}

sub _emitStop {
	my $token = shift;
	return unless $token && $token->{id};
	my $client = Slim::Player::Client::getClient($token->{id});
	return unless $client && $client->power() && !_isGroup($client);
	return if eval { $client->isPlaying() };
	_fireTrigger($client, 'stop');
}

sub _cancelStop {
	my $client = shift;
	return unless $client && $stopToken{$client->id};
	Slim::Utils::Timers::killTimers($stopToken{$client->id}, \&_emitStop);
}

sub _playerEvent {
	my $request = shift;
	return unless $stateReady;
	my $client = $request->client || return;
	return if _isGroup($client);
	if ($request->isCommand([['playlist'], ['newsong']])) {
		my $id = $client->id;
		my $wasPlaying = $playing{$id};
		$playing{$id} = 1;
		_fireTrackTriggers($client);
		_fireTrigger($client, 'play') unless $wasPlaying;
		return;
	}
	if ($request->isCommand([['playlist'], ['pause']])) {
		# 0 resumes. A pause keeps the session, so only a real stop ends it.
		my $bit = $request->getRequest(2);
		$bit = $request->getParam('_newvalue') unless defined $bit;
		if (defined $bit && "$bit" eq '0' && !$playing{$client->id}) {
			$playing{$client->id} = 1;
			_fireTrigger($client, 'play');
		}
		return;
	}
	if ($request->isCommand([['playlist'], ['stop']])) {
		my $id = $client->id;
		return unless $playing{$id};
		$playing{$id} = 0;
		return unless $client->power();
		_scheduleStop($client);
		return;
	}
	if ($request->isCommand([['playlist'], ['sync']])) {
		_refreshSync(1);
	}
}

sub _syncNote {
	return unless $stateReady;
	_refreshSync(1);
}

sub _refreshSync {
	my $trust = shift;
	for my $c (_realClients()) {
		my $id = $c->id;
		my $now = eval { $c->isSynced() } ? 1 : 0;
		if (!exists $synced{$id}) {
			$synced{$id} = $now;
			_fireTrigger($c, 'join') if $trust && $now;
			next;
		}
		next if $synced{$id} == $now;
		$synced{$id} = $now;
		_fireTrigger($c, $now ? 'join' : 'leave');
	}
}

# Geometric sun altitude. Down means below the horizon, with the usual
# 0.833° allowance for refraction. Undef when latitude or longitude is empty.
sub _sunIsDown {
	my $lat = _coord($prefs->get('sunLat'), 90);
	my $lon = _coord($prefs->get('sunLon'), 180);
	return undef if $lat eq '' || $lon eq '';
	my $alt = _sunAltitude(0 + $lat, 0 + $lon, time());
	return undef unless defined $alt;
	return $alt < -0.833 ? 1 : 0;
}

sub _floor {
	my $x = shift;
	return int($x) if $x >= 0;
	return int($x) == $x ? $x : int($x) - 1;
}

sub _wrap {
	my ($x, $m) = @_;
	return 0 if !$m;
	my $y = $x - $m * _floor($x / $m);
	$y += $m if $y < 0;
	return $y;
}

sub _sunAltitude {
	my ($lat, $lon, $epoch) = @_;
	my ($sec, $min, $hour, $mday, $mon, $year) = gmtime($epoch);
	$year += 1900;
	$mon += 1;
	my $a = _floor((14 - $mon) / 12);
	my $y = $year + 4800 - $a;
	my $m = $mon + 12 * $a - 3;
	my $jday = $mday + _floor((153 * $m + 2) / 5) + 365 * $y + _floor($y / 4) - _floor($y / 100) + _floor($y / 400) - 32045;
	my $frac = ($hour - 12) / 24 + $min / 1440 + $sec / 86400;
	my $n = ($jday + $frac) - 2451545.0;
	my $L = _wrap(280.460 + 0.9856474 * $n, 360);
	my $g = _wrap(357.528 + 0.9856003 * $n, 360);
	my $pi = 4 * atan2(1, 1);
	my $g_rad = $g * $pi / 180;
	my $lambda = _wrap($L + 1.915 * sin($g_rad) + 0.020 * sin(2 * $g_rad), 360);
	my $lambda_rad = $lambda * $pi / 180;
	my $eps = 23.439 - 0.0000004 * $n;
	my $eps_rad = $eps * $pi / 180;
	my $dec = _asin(sin($eps_rad) * sin($lambda_rad));
	my $ra = atan2(cos($eps_rad) * sin($lambda_rad), cos($lambda_rad));
	my $ra_deg = $ra * 180 / $pi;
	$ra_deg += 360 if $ra_deg < 0;
	my $gmst = _wrap(280.46061837 + 360.98564736629 * $n, 360);
	my $ha = _wrap($gmst + $lon - $ra_deg, 360);
	$ha -= 360 if $ha > 180;
	my $lat_rad = $lat * $pi / 180;
	my $ha_rad = $ha * $pi / 180;
	my $sin_alt = sin($lat_rad) * sin($dec) + cos($lat_rad) * cos($dec) * cos($ha_rad);
	$sin_alt = 1 if $sin_alt > 1;
	$sin_alt = -1 if $sin_alt < -1;
	return _asin($sin_alt) * 180 / $pi;
}

sub _asin {
	my $x = shift;
	return atan2($x, sqrt(1 - $x * $x));
}

1;
