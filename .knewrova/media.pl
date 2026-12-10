use strict;
use warnings;
use Cwd qw(abs_path);
use Digest::SHA;
use File::Basename qw(basename dirname);
use File::Copy qw(copy);
use File::Find;
use File::Path qw(make_path);
use File::Temp qw(tempfile);
use JSON::PP;
use MIME::Base64 qw(encode_base64 decode_base64);
use Encode qw(decode FB_DEFAULT);

my ($git, $root, $state, $share, $age) = @ARGV;
chdir $root or die "$root: $!";
$age = 5 unless defined $age;
my $json = JSON::PP->new->ascii->canonical;
sub read_bytes {
    open my $f, '<:raw', $_[0] or die "read $_[0]: $!";
    local $/;
    my $data = <$f>;
    close $f or die $!;
    return $data // '';
}
sub atomic_write {
    my ($path, $data) = @_;
    my ($f, $tmp) = tempfile('.knewrova-XXXXXXXX', DIR => dirname($path), UNLINK => 0);
    binmode $f;
    print {$f} $data or die $!;
    close $f or die $!;
    if (-e $path) { chmod((stat($path))[2] & 0777, $tmp) or die $!; }
    rename $tmp, $path or do { unlink $tmp; die "replace $path: $!"; };
}
sub output {
    open my $f, '-|', $git, @_ or die "git: $!";
    binmode $f;
    local $/;
    my $out = <$f> // '';
    close $f or die "git @_ failed";
    return $out;
}
sub run {
    system { $git } $git, @_ and die "git @_ failed";
}
sub lines0 { return grep { length } split /\0/, output(@_); }
sub index_oid {
    my ($p) = @_;
    my $value = output('ls-files', '--stage', '-z', '--', $p);
    return '' unless length $value;
    $value =~ /^\d+ ([a-f0-9]+) 0\t/ or die "unmerged index: $p";
    return $1;
}
sub staged_equal {
    my ($p) = @_;
    my $oid = output('hash-object', "--path=$p", '--', $p);
    chomp $oid;
    return $oid eq index_oid($p);
}
sub plain_file {
    my ($p) = @_;
    return 0 unless -f $p && !-l $p && $p !~ /[\r\n]/;
    my $part = $p;
    while ($part ne '.') {
        return 0 if -l $part;
        $part = dirname($part);
    }
    my $abs = abs_path($p);
    return defined $abs && index($abs, abs_path('.') . '/') == 0;
}
sub image_path { $_[0] =~ /\.(?:png|jpe?g|gif|bmp|tiff?|webp|avif|svg|heic|heif)$/i }
sub digest {
    open my $f, '<:raw', $_[0] or die "read $_[0]: $!";
    my $sha = Digest::SHA->new(256)->addfile($f)->hexdigest;
    close $f or die $!;
    return $sha;
}
my $journal = "$state/media-pending.json";
sub save_journal {
    my ($j) = @_;
    # Store path bytes independently from the human-readable UTF-8 label.
    my $encode_path = sub {
        my %entry = %{$_[0]};
        $entry{path_b64} = encode_base64($entry{path}, '');
        $entry{path} = decode('UTF-8', $entry{path}, FB_DEFAULT);
        return \%entry;
    };
    my %record = %$j;
    $record{notes} = [map {$encode_path->($_)} @{$j->{notes}}];
    $record{images} = [map {$encode_path->($_)} @{$j->{images}}];
    $record{exclude} = $encode_path->($j->{exclude}) if $j->{exclude};
    atomic_write($journal, $json->encode(\%record));
}
sub recover {
    return unless -f $journal;
    my $j = $json->decode(read_bytes($journal));
    for my $entry (@{$j->{notes}}, @{$j->{images}}, ($j->{exclude} // ())) {
        die "Invalid recovery path in $journal" unless defined $entry->{path_b64};
        $entry->{path}=decode_base64($entry->{path_b64});
    }
    # Restore only paths whose contents and index are still known to this transaction.
    # Keep the journal if Obsidian or another process has subsequently edited anything.
    for my $n (@{$j->{notes}}) {
        my $p = $n->{path};
        my $before = decode_base64($n->{before});
        my $after = decode_base64($n->{after});
        die "Manual recovery required for $p (see $journal)\n" unless plain_file($p);
        my $cur = read_bytes($p);
        die "New edit preserved; recover manually: $p ($journal)\n"
            if $cur ne $before && $cur ne $after;
        my $oid = index_oid($p);
        die "New staged edit preserved: $p ($journal)\n"
            if $oid ne $n->{old_oid} && !($n->{new_oid} && $oid eq $n->{new_oid});
    }
    for my $i (@{$j->{images}}) {
        my $oid = index_oid($i->{path});
        die "New staged image preserved: $i->{path} ($journal)\n"
            if length($oid) && $oid ne $i->{oid};
    }
    my $exclude = $j->{exclude};
    if (defined $exclude) {
        my $now = -e $exclude->{path} ? read_bytes($exclude->{path}) : '';
        die "Changed exclude file preserved: $journal\n"
            if $now ne decode_base64($exclude->{before}) && $now ne decode_base64($exclude->{after});
    }
    for my $n (@{$j->{notes}}) {
        my $p = $n->{path};
        my $before = decode_base64($n->{before});
        atomic_write($p,$before) if read_bytes($p) ne $before;
        run('update-index','--cacheinfo',$n->{mode},$n->{old_oid},$p);
    }
    for my $i (@{$j->{images}}) {
        run('update-index','--add','--cacheinfo',$i->{mode},$i->{oid},$i->{path});
    }
    atomic_write($exclude->{path},decode_base64($exclude->{before})) if defined $exclude;
    unlink $journal or die $!;
}
sub uri_base {
    my ($path) = @_;
    my $base = abs_path($path);
    if (defined $base && ($^O eq 'msys' || $^O eq 'cygwin')) {
        open my $f, '-|', 'cygpath', '-m', $base or die $!;
        $base = <$f>; close $f or die 'cygpath failed'; chomp $base;
    }
    $base //= $path;
    $base =~ s{^([A-Za-z]:/)}{/$1};
    $base =~ s{/$}{};
    return $base;
}
if (defined $ENV{KNEWROVA_VERIFY_TREE}) {
    exit unless length($share // '');
    my $tree = $ENV{KNEWROVA_VERIFY_TREE};
    my $expected = uri_base($share);
    my %objects = map { $_=>1 } lines0('diff-tree','--root','-m','-r','--no-commit-id','--diff-filter=ACM','--name-only','-z',$tree);
    for my $p (keys %objects) {
        next unless $p =~ /\.md$/i;
        my $body=output('show',"$tree:$p");
        while ($body =~ m{<file://([^>\r\n]+/([a-f0-9]{64}\.[a-z0-9]+))>}g) {
            my ($uri,$filename)=($1,$2);
            $uri =~ s/%([0-9a-fA-F]{2})/chr(hex($1))/ge;
            next unless index(lc($uri),lc("$expected/")) == 0;
            my $asset="$share/$filename";
            die "Missing or corrupt published image: $filename\n" unless -f $asset && !-l $asset && digest($asset) eq substr($filename,0,64);
        }
    }
    exit;
}
make_path($state);
recover();
exit if defined $ENV{KNEWROVA_RECOVER_ONLY};
exit unless length($share // '');
my @staged = lines0('diff','--cached','--name-only','--diff-filter=ACM','-z','--');
exit unless grep {/\.md$/i} @staged;
my @tracked = lines0('ls-files','--cached','-z');
my %paths = map { $_ => 1 } (@tracked, lines0('ls-files','--others','--exclude-standard','-z'));
# A previously offloaded, locally retained image can be referenced again.
if (-d '__Attachments') {
    find({no_chdir=>1,wanted=>sub { $paths{$File::Find::name}=1 if image_path($File::Find::name) && plain_file($File::Find::name); }}, '__Attachments');
}
my %images;
for my $p (sort keys %paths) {
    next unless image_path($p) && plain_file($p);
    push @{$images{basename($p)}}, $p;
}
my %copies;
my @notes;
sub encode_uri {
    my ($s) = @_;
    $s =~ s/([^A-Za-z0-9._~\/:\-])/sprintf("%%%02X",ord($1))/ge;
    return $s;
}
sub destination {
    my ($p) = @_;
    return $copies{$p} if exists $copies{$p};
    die "Media share unavailable: $share\n" unless -d $share;
    my $sha = digest($p);
    my ($ext) = $p =~ /(\.[^.]+)$/;
    my $name = $sha . lc($ext);
    my $dest = "$share/$name";
    my $base = uri_base($share);
    return $copies{$p} = {sha=>$sha, dest=>$dest, uri=>'file://' . encode_uri("$base/$name")};
}

# Resolve only known, plain local image files. Unsupported or ambiguous syntax
# stays unchanged, including fenced/inline code and external URLs.
sub replace_image {
    my ($target,$width,$old,$note,$alt,$markdown) = @_;
    my $path;
    if ($markdown) {
        return $old if $target =~ m{^(?:[a-z][a-z0-9+.-]*:|/|\\)}i || $target =~ /[#?]/;
        $target =~ s/%([0-9a-fA-F]{2})/chr(hex($1))/ge;
        my $candidate = abs_path(dirname($note).'/'.$target);
        my $root = abs_path('.');
        if (defined $candidate && index($candidate,"$root/")==0) {
            $candidate=substr($candidate,length($root)+1);
            $path=$candidate if exists $paths{$candidate};
        }
    } elsif ($target =~ m{/}) {
        $path=$target if exists $paths{$target};
    } else {
        my $matches=$images{$target} // [];
        $path=$matches->[0] if @$matches==1;
    }
    return $old unless defined $path && image_path($path) && plain_file($path)
        && (!length(index_oid($path)) || staged_equal($path));
    my $uri=destination($path)->{uri};
    unless ($markdown) {
        $alt=basename($path);
        $alt =~ s/[\[\]\\]/\\$&/g;
        $alt .= "|$width" if defined $width;
    }
    return "![$alt](<$uri>)";
}
sub rewrite {
    my ($data,$note)=@_;
    my ($fence,$out)=('','');
    for my $line (split /(?<=\n)/,$data) {
        if ($line =~ /^\s*(`{3,}|~{3,})/) {
            my $marker=$1;
            if (!$fence) { $fence=$marker; }
            elsif (substr($marker,0,1) eq substr($fence,0,1) && length($marker)>=length($fence)) { $fence=''; }
        } elsif (!$fence && $line !~ /`|^ {4}|^\t/) {
            $line =~ s{(?<!\\)!\[\[([^\]\r\n#|]+)(?:\|(\d+(?:x\d+)?))?\]\]}{
                replace_image($1,$2,$&,$note,undef,0)
            }ge;
            # Angle destinations support spaces and parentheses; bare paths
            # allow one balanced pair (ambiguous/escaped syntax is preserved).
            $line =~ s{(?<!\\)!\[([^\]\r\n]*)\]\((?:<([^<>\r\n]+)>|((?:[^()\s<>\\]|\([^()\r\n]*\))+))\)}{
                replace_image(defined($2)?$2:$3,undef,$&,$note,$1,1)
            }ge;
        }
        $out.=$line;
    }
    return $out;
}
for my $p (@staged) {
    next unless $p =~ /\.md$/i && plain_file($p) && staged_equal($p);
    my $before = read_bytes($p);
    if (time - (stat($p))[9] < $age) {
        # Leave a staged active edit for the next automatic backup.
        die "Recent image embed; retry after the quiet interval: $p\n"
            if $before =~ /!\[/;
        next;
    }
    my $after = rewrite($before,$p);
    next if $before eq $after;
    my ($mode) = output('ls-files','--stage','-z','--',$p) =~ /^(\d+)/;
    push @notes, {path=>$p, before=>encode_base64($before,''), after=>encode_base64($after,''), old_oid=>index_oid($p), mode=>$mode};
}
exit unless @notes;
# Transfer and verify ALL objects before modifying any note/index. Reuse only
# verified objects, and keep the local image even after removing its index entry.
for my $p (sort keys %copies) {
    my $i = $copies{$p};
    if (!-e $i->{dest}) {
        my ($f,$tmp) = tempfile('.knewrova-media-XXXXXXXX',DIR=>$share,UNLINK=>0);
        close $f;
        eval {
            copy($p,$tmp) or die $!;
            die "Image changed during transfer: $p" unless digest($tmp) eq $i->{sha};
            rename $tmp,$i->{dest} or die "publish $tmp: $!";
        };
        my $e = $@;
        unlink $tmp if -e $tmp;
        die $e if $e;
    }
    die "Media hash mismatch: $p" unless !-l $i->{dest} && digest($i->{dest}) eq $i->{sha};
}
my %visible_notes = map { $_=>1 } grep {/\.md$/i && plain_file($_)} keys %paths;
find({ no_chdir=>1, wanted=>sub {
    my $p=$File::Find::name;
    if (-d $p && (basename($p) =~ /^\.(?:git|obsidian|knewrova|github)$/ || -l $p)) { $File::Find::prune=1; return; }
    $p =~ s{^\./}{};
    $visible_notes{$p}=1 if $p =~ /\.md$/i && plain_file($p);
}}, '.');
my %after = map { $_->{path} => decode_base64($_->{after}) } @notes;
my @remove;
my $expath = output('rev-parse','--git-path','info/exclude'); chomp $expath;
$expath = abs_path(dirname($expath)) . '/' . basename($expath);
my $exbefore = -e $expath ? read_bytes($expath) : '';
my $exafter = $exbefore;
my %new = map {$_=>1} lines0('diff','--cached','--name-only','--diff-filter=A','-z','--');
for my $p (sort keys %copies) {
    next unless $new{$p} && staged_equal($p) && digest($p) eq $copies{$p}{sha};
    my $basename = basename($p);
    # Untrack only new images for which no other local Markdown mentions the
    # original name. Conservative: ambiguous and unsupported references stay tracked.
    my $still_needed = 0;
    for my $md (keys %visible_notes) {
        next unless $md =~ /\.md$/i && plain_file($md);
        my $text = exists $after{$md} ? $after{$md} : read_bytes($md);
        # The converted link's alt text may include the original name.
        $text =~ s/!\[[^\]\n]*\]\(<file:\/\/[^>\n]+>\)//g;
        if (index(lc($text), lc($basename)) >= 0 || index(lc($text),lc(encode_uri($basename))) >= 0) {
            $still_needed=1; last;
        }
    }
    next if $still_needed;
    my ($mode) = output('ls-files','--stage','-z','--',$p) =~ /^(\d+)/;
    push @remove,{path=>$p,mode=>$mode,oid=>index_oid($p)};
    my $pattern = $p; $pattern =~ s/([\\*?\[\] ])/\\$1/g;
    $exafter .= "\n/$pattern\n";
}
# Recheck every planned note before the first mutation.
for my $n (@notes) {
    die "Active edit deferred: $n->{path}\n" unless read_bytes($n->{path}) eq decode_base64($n->{before}) && index_oid($n->{path}) eq $n->{old_oid};
}
my $j = {notes=>\@notes,images=>\@remove};
$j->{exclude}={path=>$expath,before=>encode_base64($exbefore,''),after=>encode_base64($exafter,'')} if @remove;
save_journal($j);
eval {
    for my $n (@notes) {
        my $p=$n->{path};
        die "Active edit deferred: $p" unless read_bytes($p) eq decode_base64($n->{before}) && index_oid($p) eq $n->{old_oid};
        atomic_write($p,decode_base64($n->{after}));
        my $new = output('hash-object','-w',"--path=$p",'--',$p); chomp $new;
        $n->{new_oid}=$new; save_journal($j);
        die "New edit preserved: $p" unless read_bytes($p) eq decode_base64($n->{after});
        run('update-index','--cacheinfo',$n->{mode},$new,$p);
    }
    for my $i (@remove) {
        die "Image changed: $i->{path}" unless staged_equal($i->{path}) && digest($i->{path}) eq $copies{$i->{path}}{sha};
        run('rm','--cached','--',$i->{path});
    }
    if (@remove) {
        my $now = -e $expath ? read_bytes($expath) : '';
        die 'Exclude file was concurrently edited.' unless $now eq $exbefore;
        atomic_write($expath,$exafter);
    }
};
my $error=$@;
if ($error) { recover(); die $error; }
# Retain transaction backup for recovery, even after successful staging.
my ($backup,$backup_path)=tempfile('media-complete-XXXXXXXX',DIR=>$state,UNLINK=>0);
close $backup;
rename $journal,$backup_path or die $!;
