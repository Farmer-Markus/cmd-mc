#!/usr/bin/env bash
set -e # Exit on error

ERR_MSG_DOWNLOAD='Please connect to internet, rerun the installation command, allow updates and try again'
ERR_NOFILE='ERR: File not found'
ERR_MSG_HASH='ERR: Hash validation failed'

VERSION_MANIFEST="https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
# For assets folder
RES_URL="https://resources.download.minecraft.net" # <first 2 letters of hash>/<full hash>

maxWorkers=5 # For parallel downloads


# Print message to user (stderr)
function msg()
{
	echo "$@" >&2
}


# Get cache dir
# $1 launcher dir
#
# stdout <- full path
function getCachePath()
{
	realpath -m "${1}/.cache"
}


# Get libs dir
# $1 launcher dir
#
# stdout <- full path
function getlibsPath()
{
	realpath -m "${1}/libraries"
}


# Get assets dir
# $1 launcher dir
#
# stdout <- full path
function getAssetsPath()
{
	realpath -m "${1}/assets"
}


# Get specific version dir
# $1 launcher dir
# $2 version
#
# stdout <- full path
function getVerPath()
{
	realpath -m "${1}/versions/${2}"
}


# Get path to client file
# $1 version path
#
# stdout <- full path
function getClientPath()
{
	realpath -m "${1}/client.jar"
}


# Get dir to extract native executables to
# and set as java native dir
# $1 game dir
#
# stdout <- full path
function getNativeExtractDir()
{
	realpath -m "${1}/.natives"
}


# Do api request
# $1 url
#
# stdout <- Content
function req()
{
	curl -s -X 'GET' "$1" -H 'accept: application/json' 2>/dev/null
}


# Will download and overwrite file
# Creates parent directories
# $1 url
# $2 outFile
#
# $? <- success
function mkdownl()
{
	msg "Downloading $1 -> $2"
	curl --create-dirs -sS "$1" -o "$2" 2>/dev/null
}


# Check sha1sum of file
# $1 file to check
# $2 sha1
#
# $? <- success
function chsha1()
{
	[[ ! -f $1 ]] && return 1
	echo "$2 $1" | sha1sum --check --status 2>/dev/null
}


# Get/update/save versions manifest
# Will redownload manifest on every call!
# Struct contains all available mc versions
# $1 launcher dir
# $2 save (default: true)
# $3 no downloads (default: false)
#
# stdout <- verManifestStruct
function getVersionsManifestStruct()
{
	local ldir="${1:?Launcher dir must be set!}"
	local save="${2:-true}"
	local nd="${3:-false}"

	local manFile
	manFile="$(getCachePath "$ldir")/version-manifest.json"

	if $nd; then
		if [[ ! -f $manFile ]]; then
			msg "${ERR_NOFILE} ${manFile}"
			msg "$ERR_MSG_DOWNLOAD"
			exit 1
		fi

		cat "$manFile"
		return
	fi

	if ! $save; then
		req "$VERSION_MANIFEST" && return

		msg 'Failed to update manifest, probably running offline'
		if ! cat "$manFile"; then
			msg 'ERR: Failed to read local copy! Please connect to internet and try again'
			exit 1
		fi

		return
	fi


	if mkdownl "$VERSION_MANIFEST" "$manFile"; then
		msg 'Version manifest updated!'
	else
		msg 'WARN: Failed to update version manifest, running offline?'
	fi

	cat "$manFile"
}


# Get/update/save manifest for specific version
# An entry of the versionsManifest versions list
# $1 versions manifest struct
# $2 version
#
# stdout <- versionsManifest_VersionStruct
function getVersionsManifest_VersionStruct()
{
	local versManStruct="${1:?Version manifest struct must be set!}"
	local ver="${2:?Version must be set!}"

	if [[ $ver == 'latest' ]]; then
		ver="$(jq -r '.latest.release' <<< "$versManStruct")"
	fi

	local resp
	resp="$(jq --arg v "$ver" '.versions[] | select(.id == $v)' <<< "$versManStruct")"
	if [[ -z $resp ]]; then
		msg "ERR: Version ${ver} is not available!"
		exit 1
	fi
	echo "$resp"
}


# Get/update/save game manifest, only redownloads if hash is invalid
# Manifest for specific version of game
# $1 versionsManifestStruct_VersionStruct
# $2 launcher dir
# $3 save (default: true)
# $4 no downloads (default: false)
function getGameManifestStruct()
{
	local verManStruct_verStruct="${1:?VersionManifestStruct_VersionStruct not set!}"
	local ldir="${2:?launcher dir not set!}"
	local save="${3:-true}"
	local nd="${4:-false}"

	local ver
	local gameManifestFile
	ver="$(jq -r '.id' <<< "$verManStruct_verStruct")"
	gameManifestFile="$(getVerPath "$ldir" "$ver")/manifest.json"

	local hash
	hash="$(jq -r '.sha1' <<< "$verManStruct_verStruct")"

	if $nd; then
		if [[ ! -f $gameManifestFile ]]; then
			msg "${ERR_NOFILE} ${gameManifestFile}"
			msg "$ERR_MSG_DOWNLOAD"
			exit 1
		fi
	fi

	if chsha1 "$gameManifestFile" "$hash"; then
		cat "$gameManifestFile"
		return
	fi

	# sha1 failed, try loading online
	local url
	url="$(jq -r '.url' <<< "$verManStruct_verStruct")"

	if $save; then
		if ! mkdownl "$url" "$gameManifestFile"; then
			msg "WARN: Download of game manifest for version ${ver} failed, running offline?"
		fi
	else
		req "$url" && return
		msg "WARN: Failed to get game manifest for version ${ver}, running offline?"
	fi

	if ! cat "$gameManifestFile"; then
		msg 'ERR: Game manifest file not found and could not be downloaded!'
		msg 'Please connect to internet and ty again'
		exit 1
	fi
}


# Check & download client
# $1 game manifest structure
# $2 launcher dir
# $3 no downloads (default: false)
#
# stdout <- path to client.jar
function doClient()
{
	msg 'Checking client'
	local gameMan="${1:?Game manifest structure not set!}"
	local ldir="${2:?Launcher dir not set!}"
	local nd="${3:-false}"

	local ver
	local clStruct
	local clHash
	local clUrl
	ver="$(jq -r '.id' <<< "$gameMan")"
	clStruct="$(jq '.downloads.client' <<< "$gameMan")"
	clHash="$(jq -r '.sha1' <<< "$clStruct")"
	clUrl="$(jq -r '.url' <<< "$clStruct")"

	local verPath
	local clFile
	verPath="$(getVerPath "$ldir" "$ver")"
	clFile="$(getClientPath "$verPath")"

	if ! $nd; then
		if chsha1 "$clFile" "$clHash"; then
			echo "$clFile"
			msg 'Client up to date'
			return
		fi

		if ! mkdownl "$clUrl" "$clFile"; then
			msg 'WARN: Downloading client failed!'
		fi
	fi

	if [[ ! -f $clFile ]]; then
		msg 'ERR: Client not found!'
		msg "$ERR_MSG_DOWNLOAD"
		exit 1
	fi

	echo "$clFile"
	msg 'Client complete'
}



# Check if library rules allows os.name
# Please use "jq -c" to format each entry as one line
# $1 rules array
# $2 osname "windows, osx, linux"(default 'linux')
#
# $? <- success
function checkLibRules_new()
{
	local rules="${1:?Rules array not set!}"
	local osName="${2:-linux}"

	local osAllowed=false

	local rule
	while read -r rule; do
		# First check if it matters to our os
		jq -e --arg os "$osName" '.os.name != null and .os.name != $os' <<< "$rule" > /dev/null && continue

		osAllowed="$(jq '.action == "allow"' <<< "$rule")"
	done <<< "$rules"

	[[ $osAllowed == true ]]
}


# Downloads & extracts lib
# $1 lib file path
# $2 lib hash
# $3 lib download url (default: empty) Only extracts if not set!
# $4 extract destination path (default: empty) Will only extract if set!
# $5 extract ignore (default: empty) Array of files to ignore while extracting
#
# $? <- Success
function doLib_new()
{
	local libPath="${1:-Lib file path not set!}"
	local libHash="${2:-Lib hash not set!}"
	local libUrl="${3}"
	local extrPath="${4}"
	local extrIgn="${5}"
	local nd="${6-false}"

	# Downloading
	if [[ ! -z $libUrl ]]; then
		mkdownl "$libUrl" "$libPath"

		if ! chsha1 "$libPath" "$libHash"; then
			msg "Download failed for $libUrl -> $libPath"
			msg "$ERR_MSG_HASH"
			exit 1
		fi
	fi

	# Extracting
	if [[ ! -z $extrPath ]]; then
		local ignCmd
		if [[ ! -z $extrIgn ]]; then
			ignCmd=( "-x" )

			for i in "${extrIgn[@]}"; do
				# If there is a slash at last pos, we want to exclude all
				if [[ ${i: -1} == "/" ]]; then
					ignCmd+=( "${i}*" )
				else
					ignCmd+=( "${i}" )
				fi
			done
		fi

		# Finally unzip
		unzip -qu "$libPath" -d "$extrPath" "${ignCmd[@]}"
	fi
}


# Check & download libraries
# $1 game manifest struct
# $2 launcher dir
# $3 extract dir (default: empty) Will only extract if set!
# $4 force check hashes (default: false)
# $5 no downloads (default: false)
#
# stdout <- list of libraries to be passed to the client
# TODO: may add choice for operating system (Wondering how this would run on macos'ses old bash tho
function doLibs_new()
{
	# TODO: Check hashes when installing so installing can be used to repair / verify

	msg 'Checking libs'
	local gameManifStruct="${1:?Game manifest struct not set!}"
	local ldir="${2:?Launcher dir not set!}"
	local extrDir="${3}"
	local fch="${4:-false}"
	local nd="${5:-false}"


	local libs
	local libDir
	libs="$(jq -c '.libraries[]' <<< "$gameManifStruct")"
	libDir="$(getlibsPath "$ldir")"

	# First important data
	local rules
	local native

	# Download info
	local libDownload
	local extract
	local extractExclude

	local libPath
	local libHash
	local libExists
	local libUrl

	local extrPathIfNeeded
	local libList
	local lib
	while read -r lib; do
		rules="$(jq -c '.rules[]? // empty' <<< "$lib")"
		# Skip if lib does not affect this os
		if [[ ! -z $rules ]] && ! checkLibRules_new "$rules"; then
			continue
		fi

		# Is it a native lib? Which?
		native="$(jq -r '.natives.linux? // empty' <<< "$lib")"

		# Sometimes, native binaries also have a normal artifact. But I could
		# only find completely empty jar files, so why download?
		if [[ ! -z $native ]]; then
			libDownload="$(jq --arg cls "$native" '.downloads.classifiers.[$cls]' <<< "$lib")"
		else
			libDownload="$(jq '.downloads.artifact' <<< "$lib")"
		fi

		# Check need for extraction
		# Extracting always to a temporary, instance specific directory!
		extract="$(jq 'has("extract")' <<< "$lib")"
		if $extract; then
			# Should be a bash array
			extractExclude=("$(jq -r '.extract.exclude[] // ""' <<< "$lib")")
			extrPathIfNeeded="$extrDir"
		else
			extrPathIfNeeded=
		fi


		# Now the download / check process as usual
		libPath="$(jq -r --arg ld "$libDir" '$ld + "/" + .path' <<< "$libDownload")"
		libHash="$(jq -r '.sha1' <<< "$libDownload")"
		libUrl="$(jq -r '.url' <<< "$libDownload")"

		# First check if download is necessary
		if $fch; then
			chsha1 "$libPath" "$libHash"
			libExists="$?"
		else
			[[ -f $libPath ]]
			libExists="$?"
		fi

		if [[ $libExists -eq 0 ]]; then
			# Just extract, if needed
			doLib_new "$libPath" "$libHash" "" "$extrPathIfNeeded" "${extractExclude[@]}"
		else
			if $nd; then
				msg 'ERR: Some essential libraries seem to be missing and need to be downloaded'
				msg "$ERR_MSG_DOWNLOAD"
				exit 1
			fi

			# Download, extract if needed
			doLib_new "$libPath" "$libHash" "$libUrl" "$extrPathIfNeeded" "${extractExclude[@]}"
		fi

		libList+="${libPath}:"
	done <<< "$libs"

	wait
	echo "${libList::-1}"
	msg 'Libraries complete'
}


# Check & download single asset
# $1 assetHashPart <first 2 letters of hash>/<hash>
# $2 path to objects directory inside assets directory
function doAsset()
{
	local asset="${2}/${1}"
	local url="${RES_URL}/${1}"

	mkdownl "$url" "$asset"
	# Use length of sha1 to get hash
	if ! chsha1 "$asset" "${1: -40}"; then
		msg "Download failed for $url -> $asset"
		msg "$ERR_MSG_HASH"
		exit 1
	fi
}


# Check & download assets
# $1 game manifest struct
# $2 launcher dir
# $3 no downloads (default: false)
#
# stdout <- asset index
function doAssets()
{
	msg 'Checking assets'
	local gameManifStruct="${1:?Game manifest structure not set!}"
	local ldir="${2:?Launcher dir not set!}"
	local nd="${3:-false}"

	local assetsDir
	assetsDir="$(getAssetsPath "$ldir")"

	local assetIndexId
	local assetIndexHash
	local assetIndexUrl
	local assetIndexFile
	assetIndexId=$(jq -r '.assetIndex.id' <<< "$gameManifStruct")
	assetIndexHash=$(jq -r '.assetIndex.sha1' <<< "$gameManifStruct")
	assetIndexUrl=$(jq -r '.assetIndex.url' <<< "$gameManifStruct")
	assetIndexFile="${assetsDir}/indexes/${assetIndexId}.json"

	mkdir -p "${assetsDir}/objects" "${assetsDir}/indexes"

	# Need to download / update index file?
	if ! $nd && ! chsha1 "$assetIndexFile" "$assetIndexHash"; then
		mkdownl "$assetIndexUrl" "$assetIndexFile"

		if ! chsha1 "$assetIndexFile" "$assetIndexHash"; then
			msg "${ERR_MSG_HASH} for ${assetIndexFile}"
			exit 1
		fi
	fi

	if [[ ! -f "$assetIndexFile" ]]; then
		msg 'ERR: Essential asset index file not found!'
		msg "$ERR_MSG_DOWNLOAD"
		exit 1
	fi

	# AssetIndexFile should exist from now on

	local objectsDir="${assetsDir}/objects"
	local assetParts
	assetParts=$(jq -r '.objects[].hash | .[:2] + "/" + .' < "$assetIndexFile")

	local assetFile=
	while read -r assetPart; do
		assetFile="${objectsDir}/${assetPart}"

		[[ -f $assetFile ]] && continue

		if $nd; then
			msg 'ERR: Some essential assets seem to be missing and need to be downloaded'
			msg "$ERR_MSG_DOWNLOAD"
			exit 1
		fi

		while (( $(jobs -r -p | wc -l) >= maxWorkers )); do
			wait -n
		done

		# Download asset
		doAsset "$assetPart" "$objectsDir" &
	done <<< "$assetParts"

	# Wait for downloads to finish
	wait

	echo "$assetIndexId"
	msg 'Assets complete'
}


# Install mc
# $1 version
# $2 launcher dir (default: .)
function instGame()
{
	local ver="${1:?Version not set!}"
	local ldir="${2:-.}"


	local versMan
	local versMan_Ver
	versMan="$(getVersionsManifestStruct "$ldir")"
	versMan_Ver="$(getVersionsManifest_VersionStruct "$versMan" "$ver")"

	# Game manifest
	local gameMan
	gameMan="$(getGameManifestStruct "$versMan_Ver" "$ldir")"

	# $ver could be 'latest'
	ver="$(jq -r '.id' <<< "$gameMan")"

	msg "Installing Minecraft ${ver} to ${ldir}"

	# 1) Download client
	local clientFile
	clientFile="$(doClient "$gameMan" "$ldir")"

	# 2) Download libraries
	local libPaths
	libPaths="$(doLibs_new "$gameMan" "$ldir" "" true)"

	# 3) Download assets
	local assetsPath
	doAssets "$gameMan" "$ldir" >/dev/null
}


# Build cmd arguments to start the mc client
# $1 game manifest struct
# $2 java executable path
# $3 java heap original size
# $4 java heap maximal size
# $5 client file
# $6 library paths
# $7 assets dir path
#
# $8 username
# $9 game dir
# $10 uuid
# $11 access token
#
# $12 Natives dir
#
# stdout <- full cmd
function buildCmd()
{
	# TODO:
	# Add argument parsing. The game struct contains available options and
	# enables / disables them using rules
	local gameVerStruct="${1:?Arg missing!}"
	local javaFile="${2:?Arg missing!}"
	local javaHeapOrig="${3:?Arg missing!}"
	local javaHeapMax="${4:?Arg missing!}"
	local clientFile="${5:?Arg missing!}"
	local libPaths="${6:?Arg missing!}"
	local assetsPath="${7:?Arg missing!}"

	local username="${8:?Arg missing!}"
	local gameDir="${9:?Arg missing!}"
	local uuid="${10:?Arg missing!}"
	local accessToken="${11:?Arg missing!}"

	local nativesDir="${12:?Arg missing!}"


	# TODO: Work on this shit
	local mainClass="$(jq -r '.mainClass' <<< "$gameVerStruct")"
	local version="$(jq -r '.id' <<< "$gameVerStruct")"
	local assetIndex="$(jq -r '.assets' <<< "$gameVerStruct")"

	echo "${javaFile} -Xms${javaHeapOrig} -Xmx${javaHeapMax} -Djava.library.path=${nativesDir} -cp '${clientFile}:${libPaths}' \
${mainClass} --username ${username} --version ${version} --gameDir ${gameDir} \
--assetsDir ${assetsPath} --assetIndex ${assetIndex} --uuid ${uuid} --accessToken ${accessToken} "

	return
	# local cmd=""
	# # Java options
	# cmd+="${9}"
	# cmd+=" -Xms2G"
	# cmd+=" -Xmx4G"

	# cmd+=" -cp"
	# # Game options
	# cmd+=" ${2}:${3}"
	# cmd+=" $(jq -r '.mainClass' <<< "$1")"
	# cmd+=" --username"
	# cmd+=" ${7}"
	# cmd+=" --gameDir"
	# cmd+=" ${8}"
	# cmd+=" --assetsDir"
	# cmd+=" ${4}"
	# cmd+=" --assetIndex"
	# cmd+=" ${5}"
	# cmd+=" --version"
	# cmd+=" ${6}"

	# cmd+=" --accessToken 0"

	# echo "$cmd"
}


# Get required java version
# $1 version (default: latest)
# $2 launcher dir (default: .)
# $3 allow updating (default: true)
#
# stdout <- java version
function getJavaVer()
{
	local ver="${1:-latest}"
	local ldir="${2:-.}"
	local upd="${3:-true}"

	local noDownloads=true
	if $upd; then
		noDownloads=false
	fi

	versMan="$(getVersionsManifestStruct "$ldir" false "$noDownloads")"
	verMan="$(getVersionsManifest_VersionStruct "$versMan" "$ver")"
	gameMan="$(getGameManifestStruct "$verMan" "$ldir" false "$noDownloads")"

	jq -r '.javaVersion.majorVersion' <<< "$gameMan"
}


# Launch game
# $1 version
# $2 launcher dir (default: .)
# $3 java executable file
# $4 java heap orig
# $5 java heap max
# $6 username
# $7 game directory (like .minecraft)
# $8 player uuid
# $9 accessToken
# $10 allow updating (default: false)
function startGame()
{
	# Game currently startable when not installed which will install it!
	local ver="${1:?Version not set!}"
	local ldir="${2:-.}"

	local jarFile="${3:?Java executable not set!}"
	local javaHeapOrig="${4:?Java heap original memory not set!}"
	local javaHeapMax="${5:?Java heap maximal memory not set!}"
	local username="${6:?Username not set!}"
	local gameDir="${7:?Game directory not set!}"
	local uuid="${8:?Player uuid not set!}"
	local accessToken="${9:?Access token not set!}"
	local upd="${10:-false}"

	local noDownloads=true
	if $upd; then
		noDownloads=false
	fi

	local versMan
	local versMan_Ver
	versMan="$(getVersionsManifestStruct "$ldir" true "$noDownloads")"
	versMan_Ver="$(getVersionsManifest_VersionStruct "$versMan" "$ver")"

	# Game manifest
	local gameMan
	gameMan="$(getGameManifestStruct "$versMan_Ver" "$ldir" true "$noDownloads")"

	# $ver could be 'latest'
	ver="$(jq -r '.id' <<< "$gameMan")"

	# Set dir path to store native binaries
	local nativesDir
	nativesDir="$(getNativeExtractDir "$gameDir")"


	# 1) Check client file
	local clientFile
	clientFile="$(doClient "$gameMan" "$ldir" "$noDownloads")"

	# 2) Check libraries
	local libPaths=
	libPaths="$(doLibs_new "$gameMan" "$ldir" "$nativesDir" false "$noDownloads")"

	# 3) Check assets
	local assetsPath
	assetsPath="$(getAssetsPath "$ldir")"
	doAssets "$gameMan" "$ldir" "$noDownloads" >/dev/null

	# 4) Build cmd arguments
	local cmd
	cmd="$(buildCmd "$gameMan" "$jarFile" "$javaHeapOrig" "$javaHeapMax" "$clientFile" "$libPaths" \
			"$assetsPath" "$username" "$gameDir" "$uuid" "$accessToken" "$nativesDir")"

	# 5) Start game
	msg 'Starting game'
	eval "$cmd"
}


# Get get list of available mc versions
# $1 launcher dir
# $2 allow updating (default: true)
#
# stdout <- versions list
function listVersions()
{
	local ldir="${1:?Launcher dir not set!}"
	local upd="${2:-true}"

	local noDownloads=true
	if $upd; then
		noDownloads=false
	fi

	local versMan
	versMan="$(getVersionsManifestStruct "$ldir" false "$noDownloads")"
	jq -r '.versions[].id' <<< "$versMan"
}


function printHelp()
{
    msg -e "\
Usage: ./cmd-mc.sh [OPTIONS]
Download & play minecraft

Examples:
    # Install mc 1.18 to current dir
    ./cmd-mc.sh -i -v 1.8

    # Start mc 1.18 from current dir, set '.minecraft' as game directory and use specific java installation
    ./cmd-mc.sh -v 1.18 --game-dir .minecraft -j /usr/lib/jvm/java-25-openjdk/bin/java

    # Show required java version for mc 1.18
    ./cmd-mc.sh -v 1.18 --jr

Options:
    -h, --help                                      Show this help menu
    -i, --install                                   Install latest version to 'install-dir' or change version
                                                    using '-v'
    -d, --install-dir <dir>                         Set installation directory to install / find game data to
                                                    (default: .)
    -u, --update                                    Enable update to download missing / broken files on launch
    --jr, --java-required                           Print required java version for latest or change version
                                                    using '-v'
    -a, --available                                 Print all available versions
    -j, --java <file>                               Set java executable to be used to start the client
    -v, --version <version>                         Set game version to use for action
    --ho, --heap-orig <size>                        Set heap memory allocated on startup (default: 1G)
    --hm, --heap-max <size>                         Set heap memory limit (default: 4G)
    --username <username>                           Set ingame username
    --game-dir <dir>                                Set game directory (default: .minecraft)
    --uuid <uuid>                                   Set player uuid
    --token, --accessToken                          Set account access token to allow online play"
}

## Script start ##

arg_install=false
arg_installDir='.'
arg_update=
arg_printJavaVer=false
arg_printAvailable=false
arg_jvm=''
arg_version='latest'
arg_javaHeapOrig='1G'
arg_javaHeapMax='4G'
arg_username='Player'
arg_gameDir='.minecraft'
arg_uuid='0'
arg_token='0'

while [[ $# -gt 0 ]]; do
    case $1 in
        -h|'-?'|--help)
            printHelp
            exit
            ;;

		-i|--install)
			arg_install=true
			shift
			;;

		-d|--install-dir)
			arg_installDir="$2"
			shift 2
			;;
		-u|-update)
			arg_update=true
			shift
			;;

		--jr|--java-required)
			arg_printJavaVer=true
			shift
			;;

		-a|--available)
			arg_printAvailable=true
			shift
			;;

		-j|--java)
			arg_jvm="$2"
			shift 2
			;;

		-v|--version)
            arg_version="$2"
            shift 2
            ;;

		--ho|--heap-orig)
			arg_javaHeapOrig="$2"
			shift 2
			;;

		--hm|--heap-max)
			arg_javaHeapMax="$2"
			shift 2
			;;

		--username)
			arg_username="$2"
			shift 2
			;;

		--game-dir)
			arg_gameDir="$2"
			shift 2
			;;

		--uuid)
			arg_uuid="$2"
			shift 2
			;;

		--token|--accessToken)
			arg_token="$2"
			shift 2
			;;

        *)
            msg "Unknown argument $1"
            printHelp
            exit 1
    esac
done


if $arg_printJavaVer; then
	getJavaVer "$arg_version" "$arg_installDir" "$arg_update"
	exit 0
fi

if $arg_printAvailable; then
	listVersions "$arg_installDir" "$arg_update"
	exit 0
fi

if $arg_install; then
	instGame "$arg_version" "$arg_installDir"
else
	mkdir -p "$arg_gameDir"
	startGame "$arg_version" "$arg_installDir" "$arg_jvm" "$arg_javaHeapOrig" "$arg_javaHeapMax" "$arg_username" "$arg_gameDir" "$arg_uuid" "$arg_token" "$arg_update"
fi

# req "$VER"
# response="$result"

# # Always checking for libs & assets is hell of a waste of time and disk usage
# # ...
# # or is it? dooonnggg
# doLibs "$response"
# doAssets "$response"

#echo "$libArgs"


# envsubst # IMPORTANT

