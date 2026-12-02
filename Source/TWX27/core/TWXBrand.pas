{
Copyright (C) 2026  Don Brown

Part of twxproxy-db, a port of TWX Proxy (Copyright (C) 2005 Remco Mulder
and later contributors).

This program is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program; see the LICENSE file in the root of the source.
}
{
TWXBrand: the port's own name (owner decision 2026-11-29, docs/decisions.md). The port shows
itself as "TWX Proxy DB" wherever it shows its OWN name (version/usage text, window titles,
stderr diagnostics). Never used for anything the original's users or files see: the telnet
banner, file contents (.xdb, .cts, settings, logs) and everything the goldens compare keep the
original's text.

  ProductName        'TWX Proxy DB'
  CompatVersion      the original version the port reproduces: ProgramVersion + release letter
                     ('2.7.00a')
  PortBuildId        set at build time: build.mk generates out/gen/brand/TWXBuildId.inc
                     (`git describe --always --dirty` and the UTC build date) and passes
                     -dTWX_HAVE_BUILD_ID; 'unknown' without it (no git, other build scripts)
  PortTarget         '<os>-<cpu>' of the build ('linux-x86_64', 'win64-x86_64', ...)
  ProductIdentity    'TWX Proxy DB 2.7.00a (port build <id>, <os>-<cpu>)'
}
unit TWXBrand;

interface

const
  ProductName = 'TWX Proxy DB';

function CompatVersion: string;
function PortBuildId: string;
function PortTarget: string;
function ProductIdentity: string;

implementation

uses
  SysUtils,
  Core;

{$IFDEF TWX_HAVE_BUILD_ID}
{$I TWXBuildId.inc}
{$ELSE}
const
  TWX_BUILD_ID = 'unknown';
{$ENDIF}

function CompatVersion: string;
begin
  Result := ProgramVersion + Chr(ReleaseNumber + 96);
end;

function PortBuildId: string;
begin
  Result := TWX_BUILD_ID;
end;

function PortTarget: string;
begin
  Result := LowerCase({$I %FPCTARGETOS%}) + '-' + LowerCase({$I %FPCTARGETCPU%});
end;

function ProductIdentity: string;
begin
  Result := ProductName + ' ' + CompatVersion + ' (port build ' + PortBuildId + ', ' + PortTarget + ')';
end;

end.
