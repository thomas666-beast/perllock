package PerlLock::CPANfile;
use strict;
use warnings;

sub parse_file {
    my ($class, $path) = @_;
    open my $fh, '<', $path or die "Cannot open $path: $!\n";
    my $src = do { local $/; <$fh> };
    close $fh;
    return $class->parse_string($src, $path);
}

sub parse_string {
    my ($class, $src, $name) = @_;
    $name = 'cpanfile' unless defined $name;
    my $self = bless { reqs => {}, phase => 'runtime', features => {} }, $class;

    local $PerlLock::CPANfile::Sandbox::CTX = $self;
    my $ok = eval "package PerlLock::CPANfile::Sandbox;\n#line 1 \"$name\"\n$src\n;1";
    die "Failed to parse $name: $@" unless $ok;
    return $self;
}

sub requirements {
    my ($self, %o) = @_;
    my $phases = $o{phases}        || ['runtime'];
    my $rels   = $o{relationships} || ['requires'];
    my $reqs   = $o{feature} ? ($self->{features}{ $o{feature} } || {}) : $self->{reqs};
    my %out;
    for my $p (@$phases) {
        for my $r (@$rels) {
            my $h = $reqs->{$p}{$r} or next;
            $out{$_} = $h->{$_} for keys %$h;
        }
    }
    return \%out;
}

sub features { return sort keys %{ $_[0]{features} } }

package PerlLock::CPANfile::Sandbox;
our $CTX;

sub _add {
    my ($rel, $mod, $ver) = @_;
    die "requirement needs a module name\n" unless defined $mod;
    $ver = 0 unless defined $ver;
    $CTX->{reqs}{ $CTX->{phase} }{$rel}{$mod} = $ver;
    return;
}

sub requires   { _add('requires',   @_) }
sub recommends { _add('recommends', @_) }
sub suggests   { _add('suggests',   @_) }
sub conflicts  { _add('conflicts',  @_) }

sub on {
    my ($phase, $code) = @_;
    local $CTX->{phase} = $phase;
    $code->();
    return;
}

sub feature {
    my ($id, @rest) = @_;
    my $code = pop @rest;
    local $CTX->{reqs} = ($CTX->{features}{$id} = {});
    $code->();
    return;
}

1;
