# 04. Deploy and Roll Back

## Deploy

A deploy is automatic.

1. Merge the change into `main`.
2. The checks of `test.yaml` run. If all of them pass, its `deploy` job starts `deploy.yaml`.
3. The workflow builds a new image (approximately 15 minutes).
4. The workflow replaces the instance. **The app is out of operation for approximately 3 minutes, and the sessions that are open end.**
5. The workflow waits until the new instance reports a healthy app.

To deploy at a quiet time, merge at a quiet time.

The summary page of the workflow run shows the ID of the new image and the ID of the image before it.

## Roll Back

Use this procedure when a release is bad. It puts an old image back in operation. It does not change the code in `main`.

1. Find the ID of the image to go back to.
   - It is on the summary page of the deploy run that caused the problem ("Previous image").
   - Or list the images, newest first:

     ```sh
     aws ec2 describe-images --owners self --filters Name=tag:Project,Values=trip-prod \
       --query 'reverse(sort_by(Images,&CreationDate))[].[ImageId,CreationDate,Tags[?Key==`GitSha`]|[0].Value]' --output table
     ```

2. In GitHub, go to **Actions**, **deploy.yaml**, **Run workflow**. Put the image ID (`ami-...`) in the field. Run it.
3. Wait approximately 5 minutes. Open the app to make sure that it works.
4. Correct the problem in the code. Revert the bad commit in `main` if a correction will take time: the Sunday build uses `main`, and it would deploy the bad code again.

The workflow keeps the 5 newest images.

### Roll Back With No GitHub

Use this if GitHub Actions is not available.

```sh
aws ssm put-parameter --name /trip/prod/ami-id --type String --data-type aws:ec2:image \
  --value <ami-id> --overwrite
aws autoscaling start-instance-refresh --auto-scaling-group-name trip-prod
```

## The Deploy Workflow Fails

| Step that failed | Usual cause | Action |
|---|---|---|
| Build the image | A package server did not answer, or the app does not start in the image. | Read the end of the step log. Production is not changed. Run the workflow again. If "The app did not answer /healthz" is in the log, the code has a problem: correct it. |
| Replace the instance | AWS could not start the instance. | Run the workflow again. Then see [02](02-site-is-down.md). |
| Make sure that the new instance reports a healthy app | The new image does not work in production. | Roll back now. Then read the app log ([07](07-census-or-eia-outage.md#search-the-log)). |

## Change the Infrastructure

Changes to `infra/` are not automatic. A person applies them.

1. Change the files and open a pull request. CI checks the format and the syntax.
2. After the merge:

   ```sh
   cd infra
   tofu plan     # read it
   tofu apply
   ```

3. If you changed the launch template (the instance type, the disk), replace the instance:

   ```sh
   aws autoscaling start-instance-refresh --auto-scaling-group-name trip-prod
   ```
