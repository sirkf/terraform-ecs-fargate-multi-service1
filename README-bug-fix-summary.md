# Bug Fix: MongoParseError — URI Malformed, Cannot Be Parsed

## Symptom

The React frontend displayed:

```
Something went wrong!
JSON.parse: unexpected character at line 1 column 1 of the JSON data
```

The ALB returned **502 Bad Gateway** for all `/goals` API requests because the backend ECS tasks were crash-looping.

## Root Cause

Two issues combined to prevent the backend from connecting to MongoDB Atlas:

### 1. Wrong MongoDB Atlas Cluster Hostname

The `terraform.tfvars` originally pointed to an old Atlas cluster (`cluster0.vx2posj.mongodb.net`) that no longer existed. This was updated to the correct hostname (`cluster0.ihnpbbv.mongodb.net`), and `terraform apply` pushed the new value to AWS Secrets Manager.

### 2. Outdated Mongoose Version (Primary Cause)

The backend's `package.json` pinned **mongoose 5.10.3**, which uses the **MongoDB Node.js driver 3.x**. This old driver could not properly parse `mongodb+srv://` connection URIs in the Fargate environment, throwing:

```
MongoParseError: URI malformed, cannot be parsed
    at parseConnectionString (/app/node_modules/mongodb/lib/core/uri_parser.js:580:21)
```

Even after updating `package.json` to mongoose 8.x, the Docker build continued installing the old version because **`package-lock.json` was still locking dependencies to mongoose 5.x**. Since `npm install` respects the lock file over `package.json`, the built image kept shipping the broken driver.

## Fix

1. **Updated `package.json`** — mongoose `^5.10.3` → `^8.1.1`, express `^4.17.1` → `^4.18.2`, body-parser `^1.19.0` → `^1.20.2`
2. **Deleted `package-lock.json`** — so `npm install` would generate a fresh lock file with the correct dependency versions
3. **Rebuilt and pushed the Docker image** with `docker build --no-cache`
4. **Forced a new ECS deployment** to pull the updated image

## Key Takeaway

When updating a dependency version in `package.json`, always delete or regenerate `package-lock.json` — otherwise `npm install` will silently install the old locked version, especially inside Docker builds.
