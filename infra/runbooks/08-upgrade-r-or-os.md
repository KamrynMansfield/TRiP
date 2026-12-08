# 08. Upgrade R or the Operating System

These upgrades are not automatic, because they can change the results of the app.

## Upgrade R

The R version is in two files, and the two must agree:

- `packer/trip.pkr.hcl`: the default of the variable `r_version`
- `Dockerfile`: the `FROM rocker/r-ver:<version>` line

1. Change the version in the two files.
2. Open a pull request. CI builds the Docker image with the new version and runs all the tests in it, with the browser tests.
3. If the tests pass, merge. The deploy workflow builds an image with the new R version and deploys it.
4. Do the complete workflow one time in production.

If the new instance does not work, roll back ([04](04-deploy-and-roll-back.md#roll-back)).

## Upgrade Ubuntu

Do this when a new Ubuntu LTS release is one year old, or before the release in use stops getting updates (Ubuntu 26.04: 2031).

1. Make sure that the R package server has built packages for the new release on ARM64. If it does not, the image build compiles all the packages, which takes more than one hour.
2. In `packer/trip.pkr.hcl`, change the `name` filter of `source_ami_filter` to the new release.
3. Make sure that the `rocker/r-ver` image of the `Dockerfile` uses the same Ubuntu release.
4. Open a pull request, merge, and let the deploy workflow run.
5. Do the complete workflow one time in production.

## Change the Instance Size

1. Change `instance_type` in `infra/terraform.tfvars`. Use an ARM64 (Graviton) type: the image is for ARM64.
2. Run `tofu apply` in `infra/`.
3. Replace the instance:

   ```sh
   aws autoscaling start-instance-refresh --auto-scaling-group-name trip-prod --preferences MinHealthyPercentage=0
   ```

4. If the new type has more or less memory, change `MemoryHigh` and `MemoryMax` in `packer/files/trip.service` (approximately 80% of the memory), and `TRIP_WORKERS` if you want more workers. Then deploy.
