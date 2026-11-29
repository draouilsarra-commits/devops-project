pipeline {
  agent any
  options {
    timestamps()
    timeout(time: 20, unit: 'MINUTES')
  }
  stages {
    stage('Checkout') {
      steps {
        checkout scm
        sh 'git log -1 --oneline'
        sh 'echo "Tag: ${TAG_NAME}"'
      }
    }
    stage('Validate tag') {
      steps {
        sh '''
          if echo "${TAG_NAME}" | grep -Eq '^v[0-9]+\\.[0-9]+\\.[0-9]+$'; then
            echo "TAG FORMAT: OK (${TAG_NAME})"
          else
            echo "TAG FORMAT: INVALID (${TAG_NAME}), expected vX.Y.Z"
            exit 1
          fi
        '''
      }
    }
    stage('Setup') {
      steps {
        sh '''
          mkdir -p artifacts
          chmod +x smoke_test.sh
          docker --version
        '''
      }
    }
    stage('Parallel builds by Python version') {
      matrix {
        axes {
          axis {
            name 'PYTHON_VERSION'
            values '3.11', '3.12'
          }
        }
        stages {
          stage('Build') {
            steps {
              sh '''
                IMAGE="devops-app:${TAG_NAME}-py${PYTHON_VERSION}"
                mkdir -p artifacts/py${PYTHON_VERSION}
                if docker build --build-arg PYTHON_VERSION=${PYTHON_VERSION} -t $IMAGE . > artifacts/py${PYTHON_VERSION}/build.log 2>&1; then
                  cat artifacts/py${PYTHON_VERSION}/build.log
                else
                  cat artifacts/py${PYTHON_VERSION}/build.log
                  exit 1
                fi
                if [ "${PYTHON_VERSION}" = "3.12" ]; then
                  docker tag $IMAGE devops-app:${TAG_NAME}
                fi
                docker image inspect $IMAGE > artifacts/py${PYTHON_VERSION}/image_info.json
              '''
            }
          }
          stage('Run (Docker)') {
            steps {
              sh '''
                IMAGE="devops-app:${TAG_NAME}-py${PYTHON_VERSION}"
                CONTAINER="devops-app-tag-${BUILD_NUMBER}-py${PYTHON_VERSION}"
                docker run -d --name $CONTAINER $IMAGE
                IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' $CONTAINER)
                echo "Container IP: $IP"
                for i in $(seq 1 20); do
                  curl -s -o /dev/null http://$IP:5000/health && break
                  sleep 1
                done
              '''
            }
          }
          stage('Smoke Test') {
            steps {
              sh '''
                CONTAINER="devops-app-tag-${BUILD_NUMBER}-py${PYTHON_VERSION}"
                IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' $CONTAINER)
                OUT=artifacts/py${PYTHON_VERSION}/smoke_result.txt
                RC=0
                ./smoke_test.sh http://$IP:5000 > $OUT 2>&1 || RC=$?
                if [ $RC -eq 0 ]; then
                  if curl -s http://$IP:5000/health | grep -q "${PYTHON_VERSION}"; then
                    echo "VERSION CHECK: PASSED (Python ${PYTHON_VERSION})" >> $OUT
                  else
                    echo "VERSION CHECK: FAILED (expected Python ${PYTHON_VERSION})" >> $OUT
                    RC=1
                  fi
                fi
                cat $OUT
                exit $RC
              '''
            }
          }
        }
        post {
          always {
            sh '''
              CONTAINER="devops-app-tag-${BUILD_NUMBER}-py${PYTHON_VERSION}"
              docker logs $CONTAINER > artifacts/py${PYTHON_VERSION}/container.log 2>&1 || true
              docker rm -f $CONTAINER || true
            '''
          }
        }
      }
    }
    stage('Archive Artifacts') {
      steps {
        archiveArtifacts artifacts: 'artifacts/**', allowEmptyArchive: true
      }
    }
  }
  post {
    always {
      writeFile file: 'artifacts/pipeline_report.txt', text: "Job: ${env.JOB_NAME}\nBuild: #${env.BUILD_NUMBER}\nTag: ${env.TAG_NAME}\nResult: ${currentBuild.currentResult}\nImages: devops-app:${env.TAG_NAME}-py3.11, devops-app:${env.TAG_NAME}-py3.12\n"
      archiveArtifacts artifacts: 'artifacts/**', allowEmptyArchive: true
    }
  }
}