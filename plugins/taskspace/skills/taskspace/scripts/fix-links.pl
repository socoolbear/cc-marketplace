#!/usr/bin/perl
# fix-links.pl — 태스크 폴더를 옮긴 뒤 그 태스크 md 의 태스크 밖 상대 링크를 새 위치 기준으로 고친다. taskspace.sh 가 부른다.
#
#   move   <ROOT> <새 자리> <옛 자리>   방금 옮긴 태스크. 옛 자리에서 열리던 링크만 고친다. 고친 파일을 한 줄씩 출력
#   broken <ROOT>                       달 폴더 태스크의 md 가운데 고칠 링크가 있는 파일을 한 줄씩 출력 (쓰지 않음)
#   heal   <ROOT> <파일>...             그 파일들의 끊긴 링크 가운데 대상을 찾을 수 있는 것을 고친다. 고친 파일을 한 줄씩 출력
#   incoming <ROOT> <꼭대기>            옮기지 않은 문서에서, 옮긴 태스크를 가리키다 끊긴 링크를 '<파일>:<줄>␟<링크>␟<새 링크>' 로 출력 (쓰지 않음)
#
# 자리와 파일은 ROOT 기준 경로다. 보는 md 는 태스크 폴더 바로 아래와 _docs/ 바로 아래뿐이다 (repo worktree · attachments/ 는 보지 않는다).
# 고치는 것은 '](../…)' 꼴뿐이고 코드 블록 · 백틱 안은 건드리지 않는다. 대상이 실재할 때만 고친다.
use strict;
use warnings;
use Cwd qw(abs_path);

my $MONTH = qr/[0-9]{4}-(?:0[1-9]|1[0-2])/;
my $DOCS  = '_docs';
my $SEP   = "\037";

my ($mode, $root_arg, @args) = @ARGV;
die "사용법: fix-links.pl move|broken|heal|incoming <ROOT> ...\n" unless defined $root_arg;
my $root = abs_path($root_arg);
die "ROOT 가 없습니다: $root_arg\n" unless defined $root && -d $root;

# 상대 링크를 폴더 기준으로 글자로만 풀어 절대 경로로 (%20 같은 표기는 푼다)
sub resolve_link {
    my ($dir, $link) = @_;
    my @parts = grep { $_ ne '' } split m{/}, $dir;

    for my $part (split m{/}, $link) {
        next if $part eq '' || $part eq '.';
        if ($part eq '..') { pop @parts; next; }
        $part =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
        push @parts, $part;
    }

    return '/' . join '/', @parts;
}

# 폴더에서 대상으로 가는 상대 경로
sub relative_path {
    my ($dir, $target) = @_;
    my @from = grep { $_ ne '' } split m{/}, $dir;
    my @to   = grep { $_ ne '' } split m{/}, $target;

    while (@from && @to && $from[0] eq $to[0]) { shift @from; shift @to; }

    my $path = join '/', ('..') x @from, @to;
    return $path eq '' ? '.' : $path;
}

# 새 상대 경로를 원래 링크와 같은 표기로 (% 표기 · 끝 '/')
sub render_link {
    my ($dir, $target, $link) = @_;
    my $path = relative_path($dir, $target);

    $path =~ s/([%\s()<>])/sprintf '%%%02X', ord $1/ge if $link =~ /%[0-9A-Fa-f]{2}/;
    $path .= '/' if $link =~ m{/$};
    return $path;
}

sub has_generated_mark {
    my ($file) = @_;
    open my $handle, '<', $file or return 0;
    my @head = map { scalar <$handle> // '' } 1 .. 3;
    close $handle;
    return $head[0] eq "# 태스크 색인\n" && index($head[2], '<!-- 생성 파일 — `taskspace.sh index`') == 0;
}

# 옛 색인 (tasks/INDEX.md) 을 가리키면 새 색인. 새 자리에 사용자가 쓴 INDEX.md 가 있으면 옛 색인이 남으므로 그대로 둔다
sub moved_index {
    my ($path) = @_;
    return undef unless $path eq "$root/tasks/INDEX.md";
    return undef if -e "$root/INDEX.md" && !has_generated_mark("$root/INDEX.md");
    return undef if -e $path && !has_generated_mark($path);
    return undef unless -e "$root/INDEX.md" || -e $path;
    return "$root/INDEX.md";
}

# ID 마다 지금 자리 (notes.md 가 있는 폴더)
my %places;

sub load_places {
    for my $notes (glob_paths("$root/tasks", 1), glob_paths("$root/archive", 1), glob_paths("$root/archive", 2)) {
        my ($dir, $id) = $notes =~ m{^(.*/([^/]+))/notes\.md$};
        push @{ $places{$id} }, $dir;
    }
}

# <폴더>/*/notes.md (깊이 1) · <폴더>/<달>/*/notes.md (깊이 2)
sub glob_paths {
    my ($dir, $depth) = @_;
    my @dirs = $depth == 1 ? ($dir) : map { "$dir/$_" } grep { /^$MONTH$/ } list_dir($dir);
    my @found;

    for my $parent (@dirs) {
        push @found, grep { -f } map { "$parent/$_/notes.md" } list_dir($parent);
    }

    return @found;
}

sub list_dir {
    my ($dir) = @_;
    opendir my $handle, $dir or return ();
    my @names = sort grep { !/^\.\.?$/ } readdir $handle;
    closedir $handle;
    return @names;
}

# 태스크를 가리키는 경로를 ID 로 찾은 지금 자리로 바꾼다. 자리가 둘이거나 대상이 없으면 undef
sub current_target {
    my ($path) = @_;
    return undef unless $path =~ m{^\Q$root\E/(?:tasks|archive(?:/$MONTH)?)/([^/]+)(/.*)?$};
    my ($id, $rest) = ($1, $2 // '');
    my $dirs = $places{$id};

    return undef unless $dirs && @$dirs == 1;
    my $target = $dirs->[0] . $rest;
    return -e $target ? $target : undef;
}

# 문서 자리 두 곳의 md (심링크 제외). 인자는 ROOT 기준 태스크 폴더
sub task_docs {
    my ($task) = @_;
    my @files;

    for my $dir ($task, "$task/$DOCS") {
        push @files, map { "$dir/$_" } grep { /\.md$/ && -f "$root/$dir/$_" && !-l "$root/$dir/$_" } list_dir("$root/$dir");
    }

    return @files;
}

sub month_task_docs {
    my @files;

    for my $notes (glob_paths("$root/archive", 2)) {
        my ($task) = $notes =~ m{^\Q$root\E/(.*)/notes\.md$};
        push @files, task_docs($task);
    }

    return @files;
}

# 코드 블록 · 백틱을 뺀 링크마다 <고치는 함수>(경로, 줄 번호) 를 부르고, 돌려준 경로로 바꾼 본문과 바꾼 수를 낸다
sub rewrite {
    my ($file, $change) = @_;
    my ($text, $count, $fence) = ('', 0, undef);

    open my $handle, '<:raw', $file or return (undef, 0);

    while (my $line = <$handle>) {
        if (defined $fence) {
            my ($char, $length) = (substr($fence, 0, 1), length $fence);
            undef $fence if $line =~ /^[\s>]*\Q$char\E{$length,}\s*$/;
            $text .= $line;
            next;
        }

        if ($line =~ /^[\s>]*(?:(?:[-*+]|\d+[.)])\s+)*(`{3,}(?=[^`]*$)|~{3,})/) {
            $fence = $1;
            $text .= $line;
            next;
        }

        my $number = $.;
        my $replace = sub {
            my ($whole, $open, $link, $close) = @_;
            my ($path, $tail) = $link =~ /^([^#]*)(.*)$/s;
            my $new = $path eq '' ? undef : $change->($path, $number);
            return $whole unless defined $new && $new ne $path;
            $count++;
            return "$open$new$tail$close";
        };

        $line =~ s{
            (?<code>(?<!`)(?<ticks>`+)(?!`).*?(?<!`)\k<ticks>(?!`))
          | (?<angle>\]\(<)(?<alink>[^<>\n]+)(?<aclose>>)
          | (?<open>\]\()(?<link>(?:[^()<>\s]|\([^()\s]*\))+)
        }{
            defined $+{code}  ? $+{code}
          : defined $+{angle} ? $replace->($&, $+{angle}, $+{alink}, $+{aclose})
          :                     $replace->($&, $+{open}, $+{link}, '')
        }gex;
        $text .= $line;
    }

    close $handle;
    return ($text, $count);
}

sub write_file {
    my ($file, $text) = @_;
    my $permissions = (stat $file)[2] & 07777;
    my $temporary = "$file.tmp.$$";

    open my $handle, '>:raw', $temporary or die "쓸 수 없습니다: $file\n";
    print {$handle} $text or die "쓸 수 없습니다: $file\n";
    close $handle or die "쓸 수 없습니다: $file\n";
    chmod $permissions, $temporary;
    rename $temporary, $file or die "쓸 수 없습니다: $file\n";
}

sub parent_dir {
    my ($path) = @_;
    $path =~ s{/[^/]*$}{};
    return $path;
}

# 방금 옮긴 태스크 — 옛 자리에서 열리던 대상을 새 자리에서 다시 가리킨다
sub move_change {
    my ($file, $new_task, $old_task) = @_;
    my $new_dir = parent_dir("$root/$file");
    my $old_dir = "$root/$old_task" . substr $new_dir, length "$root/$new_task";

    return sub {
        my ($link) = @_;
        return undef unless $link =~ m{^\.\./};
        my $target = resolve_link($old_dir, $link);

        if ("$target/" =~ m{^\Q$root/$old_task\E/}) {
            $target = "$root/$new_task" . substr $target, length "$root/$old_task";
        } else {
            $target = moved_index($target) // $target;
        }

        return undef unless -e $target || defined moved_index("$root/tasks/INDEX.md") && $target eq "$root/INDEX.md";
        return undef if resolve_link($new_dir, $link) eq $target;
        return render_link($new_dir, $target, $link);
    };
}

# 달 폴더 태스크의 끊긴 링크 — 지금 자리와 옛 자리 (archive/<ID>) 에서 풀어 보고, 태스크를 가리키면 지금 자리로 잇는다
sub heal_change {
    my ($file) = @_;
    my $dir = parent_dir("$root/$file");
    (my $old_dir = $dir) =~ s{^(\Q$root\E/archive)/$MONTH/}{$1/};

    return sub {
        my ($link) = @_;
        return undef unless $link =~ m{^\.\./};
        my $current = resolve_link($dir, $link);
        return undef if -e $current && !defined moved_index($current);

        for my $base ($dir, $old_dir) {
            my $path = resolve_link($base, $link);
            my $target = moved_index($path) // (-e $path ? $path : current_target($path));
            return render_link($dir, $target, $link) if defined $target;
        }

        return undef;
    };
}

if ($mode eq 'move') {
    my ($new_task, $old_task) = @args;

    for my $file (task_docs($new_task)) {
        my ($text, $count) = rewrite("$root/$file", move_change($file, $new_task, $old_task));
        next unless $count;
        write_file("$root/$file", $text);
        print "$file\n";
    }
} elsif ($mode eq 'broken' || $mode eq 'heal') {
    load_places();

    for my $file ($mode eq 'broken' ? month_task_docs() : @args) {
        my ($text, $count) = rewrite("$root/$file", heal_change($file));
        next unless $count;
        write_file("$root/$file", $text) if $mode eq 'heal';
        print "$file\n";
    }
} elsif ($mode eq 'incoming') {
    load_places();
    my $top = abs_path($args[0] // $root) // $root;
    my @files = map { task_docs("tasks/$_") } list_dir("$root/tasks");
    my @dirs = ("$root/tasks", $root);

    while ($dirs[-1] ne $top && index("$dirs[-1]/", "$top/") == 0) { push @dirs, parent_dir($dirs[-1]); }

    my @paths = map { "$root/$_" } @files;
    for my $dir (@dirs) {
        push @paths, map { "$dir/$_" } grep { /\.md$/ && -f "$dir/$_" } list_dir($dir);
    }

    for my $path (@paths) {
        my $dir = parent_dir($path);
        rewrite($path, sub {
            my ($link, $number) = @_;
            return undef if $link =~ m{^(?:[A-Za-z][A-Za-z0-9+.-]*:|/|~)};
            my $old = resolve_link($dir, $link);
            return undef if -e $old;
            my $target = current_target($old) // return undef;
            print join($SEP, relative_path($top, $path) . ":$number", $link, render_link($dir, $target, $link)), "\n";
            return undef;
        });
    }
} else {
    die "알 수 없는 방식: $mode\n";
}
