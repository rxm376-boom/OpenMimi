"""Build a Wrangler configuration and Docker context for one named installation."""
import argparse
import json
import re
import shutil
import subprocess
from pathlib import Path
from urllib.parse import urlsplit

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def host(origin):
    uri = urlsplit(origin)
    if (uri.scheme != "https" or uri.path or uri.query or uri.fragment or
            not re.fullmatch(r"[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?", uri.netloc) or "." not in uri.netloc):
        raise ValueError("Supply an HTTPS origin without a path, port or credentials")
    return uri.netloc


def prepare(name, web_origin, api_origin, wildcard=False, public_config=None):
    web, api = host(web_origin), host(api_origin)
    if not re.fullmatch(r"[a-z][a-z0-9-]{0,61}[a-z0-9]|[a-z]", name):
        raise ValueError("Invalid Worker name")
    cfg = json.loads((HERE / "wrangler.json").read_text())
    cfg.update(name=name, vars={"FRONTEND_URL": web_origin, "BACKEND_URL": api_origin,
                                "MIMI_DATABASE_CA_FILE": "/app/database-ca.crt"},
               routes=[{"pattern": h, "custom_domain": True} for h in dict.fromkeys([web, api])])
    if wildcard:
        cfg["routes"].append({"pattern": f"*.{web}/*", "zone_name": web})
    image = HERE / ".image"
    if image.exists():
        shutil.rmtree(image)
    image.mkdir()
    # Git's index is the allowlist. No operator files, local credentials or old
    # Flutter builds are copied from the working directory into a Docker context.
    with subprocess.Popen(["git", "archive", "HEAD", "autogenesis", "autogenesis_frontend"],
                          cwd=ROOT, stdout=subprocess.PIPE) as archive:
        subprocess.run(["tar", "-x", "-C", str(image)], stdin=archive.stdout, check=True)
        if archive.wait():
            raise RuntimeError("Could not export committed sources")
    back, front = image / "autogenesis", image / "autogenesis_frontend"
    backend = (back / "Dockerfile").read_text()
    for p in back.iterdir():
        if p.name != "Dockerfile":
            p.rename(image / p.name)
    shutil.rmtree(back)
    flutter = (front / "Dockerfile").read_text().split("FROM nginx:alpine")[0]
    flutter = flutter.replace("COPY pubspec.yaml pubspec.lock ./",
                              "COPY autogenesis_frontend/pubspec.yaml autogenesis_frontend/pubspec.lock ./")
    flutter = flutter.replace("type=bind,source=", "type=bind,source=autogenesis_frontend/")
    flutter = flutter.replace('ARG MIMI_BACKEND_ORIGIN=""', f'ARG MIMI_BACKEND_ORIGIN="{api_origin}"')
    flutter = flutter.replace('ARG MIMI_WEB_ORIGIN=""', f'ARG MIMI_WEB_ORIGIN="{web_origin}"')
    if public_config:
        settings = json.loads(Path(public_config).read_text())
        # Only explicitly public Flutter flags from the build stage can enter an image layer.
        allowed = set(re.findall(r'^ARG ([A-Z_]+)=""$', flutter, re.M))
        for key, value in settings.items():
            if key not in allowed or not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9_./:=+-]+", value):
                raise ValueError(f"Invalid public build setting {key}")
            flutter = flutter.replace(f'ARG {key}=""', f'ARG {key}="{value}"')
    tail = (HERE / "image-tail").read_text().replace("COPY mimi-web/", "COPY --from=flutter_build /app/build/web/")
    (image / "Dockerfile").write_text(backend + "\n" + flutter + "\n" + tail)
    for src, dest in [("nginx.conf", "mimi-site.conf"), ("nginx-common.inc", "mimi-common.inc")]:
        rules = (front / src).read_text().replace("${MIMI_BACKEND_URL}", "http://127.0.0.1:4000")
        (image / dest).write_text(rules.replace("${MIMI_WEB_HOST}", web).replace("listen 80;", "listen 8080;"))
    for src, dest in [("nginx.conf", "mimi-nginx.conf"), ("mimi-start", "mimi-start"),
                      ("supabase-prod-ca-2021.crt", "supabase-prod-ca-2021.crt")]:
        shutil.copyfile(HERE / src, image / dest)
    (HERE / ".wrangler-deploy.json").write_text(json.dumps(cfg, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--name", required=True)
    parser.add_argument("--web", required=True)
    parser.add_argument("--api", required=True)
    parser.add_argument("--wildcard", action="store_true", help="Also serve event subdomains on the web DNS zone")
    parser.add_argument("--public-config", help="JSON of public browser settings, e.g. GOOGLE_WEB_CLIENT_ID")
    args = parser.parse_args()
    prepare(args.name, args.web, args.api, args.wildcard, args.public_config)
