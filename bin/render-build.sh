#!/usr/bin/env bash
# exit on error
set -o errexit

bundle install
mkdir -p storage
./bin/rails assets:precompile
./bin/rails assets:clean
./bin/rails db:prepare
./bin/rails db:seed
