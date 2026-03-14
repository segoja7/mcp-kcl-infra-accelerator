"""
Example: Using ResourceGraphDefinition

This file demonstrates how to use the generated blueprint with optional policy validation.
"""

# ============================================================================
# MIGRACIÓN DE KEYCLOAK DE CROSSPLANE A KRO
# Versión con funciones helper y expresiones CEL
# ============================================================================

import blueprints

# ============================================================================
# SECCIÓN 1: FUNCIONES HELPER
# ============================================================================
# Las funciones helper son plantillas reutilizables que construyen estructuras
# de datos. Reciben parámetros (incluyendo expresiones CEL) y devuelven objetos.

_buildPostgresContainer = lambda image: str, secretName: str -> any {
    {
        name = "postgres"
        image = image  
        ports = [{
            containerPort = 5432
        }]
        env = [
            {
                name = "POSTGRES_DB"
                value = "keycloak"  
            }
            {
                name = "POSTGRES_USER"
                value = "keycloak"  
            }
            {
                name = "POSTGRES_PASSWORD"
                valueFrom = {
                    secretKeyRef = {
                        name = secretName  
                        key = "password"
                    }
                }
            }
        ]
    }
}

_buildServiceTemplate = lambda name: str, selector: {str:str}, port: int -> any {
    {
        apiVersion = "v1"
        kind = "Service"
        metadata = {
            name = name  # Puede incluir expresiones CEL
            namespace = "default"
        }
        spec = {
            selector = selector 
            ports = [{
                port = port
                targetPort = port
                protocol = "TCP"
            }]
            type = "ClusterIP"
        }
    }
}

_includeWhenLocal = lambda isLocal: bool -> [str] {
    [r"${schema.spec.localTest}"] if isLocal else [r"${!schema.spec.localTest}"]
}

_tagsTemplate = lambda name: str, projectName: str -> [any] {
    [
        {
            key = "Name"
            value = name
        }
        {
            key = "Project"
            value = projectName
        }
    ]
}

blueprints.ResourcegraphdefinitionBlueprint {
  _metadataName = "keycloak-stack"
  
  _schema = {
    apiVersion = "v1alpha1"
    kind = "KeycloakStack"
    group = "kro.run"
    
    # Campos del spec (lo que el usuario proporciona en el claim)
    spec.projectName = "string | default=demo"
    spec.environment = "string | default=dev"  # dev = sin certificado (HTTP), prod = con certificado (HTTPS)
    spec.keycloakMode = r"""string | default="start-dev" """  # start-dev o start (producción)
    spec.keycloakReplicas = "integer | default=1"
    spec.keycloakImage = r"""string | default="quay.io/keycloak/keycloak:latest" """
    spec.keycloakAdminUser = "string | default=admin"
    spec.keycloakHostname = "string | required=true"
    spec.certificateSecretName = "string"
    spec.postgresImage = r"""string | default="postgres:15" """
    spec.postgresPassword = "string | required=true"
    
    # Configuración de producción
    spec.kcProxy = r"""string | default="" """  # forwarded, xforwarded, o vacío para deshabilitar (desarrollo local)
    spec.kcHttpEnabled = r"""boolean | default=true"""  # Permitir HTTP interno cuando proxy=edge
    spec.resourceRequestsCpu = r"""string | default="500m" """
    spec.resourceRequestsMemory = r"""string | default="1Gi" """
    spec.resourceLimitsCpu = r"""string | default="2000m" """
    spec.resourceLimitsMemory = r"""string | default="2Gi" """
    
    ###### RDS.
    spec.localTest = r"""boolean | required=true"""
    spec.rdsInstanceClass = r"""string | default="db.t3.micro" """
    spec.rdsAllocatedStorage = r"""integer | default=20"""
    spec.rdsEngineVersion = r"""string | default="15" """
    spec.rdsDBName = r"""string | default="keycloak" """
    spec.rdsUsername = r"""string | default="keycloak" """  
    
    # Opciones para manejar el password de RDS:
    # Opción 1: Password directo 
    spec.rdsPassword = "string"
    # Opción 2: Referenciar un Secret existente 
    spec.rdsPasswordSecretName = "string"
    spec.rdsPasswordSecretKey = r"""string | default="password" """
    # Opción 3: AWS Secrets Manager 
    spec.rdsManageMasterUserPassword = r"""boolean | default=false"""

    spec.rdsSubnetGroupName = "string"  
    spec.rdsSubnetIDs = "[]string" 
    spec.rdsVPCID = "string"  
    spec.rdsSecurityGroupIDs = "[]string"
    spec.rdsAllowedCIDRs = "[]string"
  }
  
  _resources = [
    {
      id = "postgresSecret"
      includeWhen = _includeWhenLocal(True)
      template = {
        apiVersion = "v1"
        kind = "Secret"
        metadata.name = r"postgres-secrets-${schema.spec.projectName}"
        metadata.namespace = "default"
        stringData = {
          username = "keycloak"
          password = r"${schema.spec.postgresPassword}"
          endpoint = "postgres-service"
          port = "5432"
        }
      }
    }
    
    {
      id = "postgresDeployment"
      includeWhen = _includeWhenLocal(True)
      template = {
        apiVersion = "apps/v1"
        kind = "Deployment"
        metadata = {
          name = r"postgres-${schema.spec.projectName}"
          namespace = "default"
        }
        spec = {
          replicas = 1
          selector = {
            matchLabels = {
              app = "postgres"
              project = r"${schema.spec.projectName}"
            }
          }
          template = {
            metadata = {
              labels = {
                app = "postgres"
                project = r"${schema.spec.projectName}"
              }
            }
            spec = {
              containers = [
                _buildPostgresContainer(
                  r"${schema.spec.postgresImage}",
                  r"${postgresSecret.metadata.name}"
                )
              ]
            }
          }
        }
      }
    }
    
    {
      id = "postgresService"
      includeWhen = _includeWhenLocal(True)
      template = _buildServiceTemplate(
        "postgres-service",
        {
          app = "postgres"
          # EXPRESIÓN CEL en el selector
          project = r"${schema.spec.projectName}"
        },
        5432  
      )
    }
    {
      id = "rdsSubnetGroup"
      includeWhen = [
        r"${!schema.spec.localTest}",
        r"${!has(schema.spec.rdsSubnetGroupName) || schema.spec.rdsSubnetGroupName == ''}",
        r"${size(schema.spec.rdsSubnetIDs) > 0}" 
      ]
      template = {
        apiVersion = "rds.services.k8s.aws/v1alpha1"
        kind = "DBSubnetGroup"
        metadata = {
            name = r"keycloak-subnet-group-${schema.spec.projectName}"
            namespace = "default"
        }
        spec = {
            name = r"keycloak-subnet-group-${schema.spec.projectName}"
            description = "Subnet group for Keycloak RDS"
            subnetIDs = r"${schema.spec.rdsSubnetIDs}"
            tags = _tagsTemplate (
                r"keycloak-subnet-group-${schema.spec.projectName}",
                r"${schema.spec.projectName}"
            )

        }                
      }
    }
    {
        id = "rdsSecurityGroup"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${!has(schema.spec.rdsSecurityGroupIDs) || size(schema.spec.rdsSecurityGroupIDs) == 0}",
            r"${has(schema.spec.rdsVPCID) && schema.spec.rdsVPCID != ''}"
        ]
        template = {
            apiVersion = "ec2.services.k8s.aws/v1alpha1"
            kind = "SecurityGroup"
            metadata = {
                name = r"keycloak-rds-sg-${schema.spec.projectName}"
                namespace = "default"
            }
            spec = {
                name = r"keycloak-rds-sg-${schema.spec.projectName}"
                description = "Security group for Keycloak RDS"
                vpcID = r"${schema.spec.rdsVPCID}"
                ingressRules = [{
                    ipProtocol = "tcp"
                    fromPort = 5432
                    toPort = 5432
                    ipRanges = r"${schema.spec.rdsAllowedCIDRs.map(cidr, {'cidrIP': cidr})}"
                }]
                tags = _tagsTemplate(
                    r"keycloak-rds-sg-${schema.spec.projectName}",
                    r"${schema.spec.projectName}"
                )
            }
        }
    }
    
    {
        id = "rdsPasswordSecret"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${!schema.spec.rdsManageMasterUserPassword}",  # NO crear si usa AWS Secrets Manager
            r"${has(schema.spec.rdsPassword) && schema.spec.rdsPassword != ''}",
            r"${!has(schema.spec.rdsPasswordSecretName) || schema.spec.rdsPasswordSecretName == ''}"
        ]
        template = {
            apiVersion = "v1"
            kind = "Secret"
            metadata = {
                name = r"rds-password-temp-${schema.spec.projectName}"
                namespace = "default"
            }
            stringData = {
                password = r"${schema.spec.rdsPassword}"
            }
        }
    }
    
    {
        id = "rdsInstance"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${!schema.spec.rdsManageMasterUserPassword}"  
        ]
        template = {
            apiVersion = "rds.services.k8s.aws/v1alpha1"
            kind = "DBInstance"
            metadata = {
                name = r"keycloak-rds-${schema.spec.projectName}"
                namespace = "default"
            }
            spec = {
                dbInstanceIdentifier = r"keycloak-rds-${schema.spec.projectName}"
                dbInstanceClass = r"${schema.spec.rdsInstanceClass}"
                engine = "postgres"
                engineVersion = r"${schema.spec.rdsEngineVersion}"
                allocatedStorage = r"${schema.spec.rdsAllocatedStorage}"
                dbName = r"${schema.spec.rdsDBName}"
                masterUsername = r"${schema.spec.rdsUsername}"
                
                masterUserPassword = {
                    name = r"${has(schema.spec.rdsPasswordSecretName) && schema.spec.rdsPasswordSecretName != '' ? schema.spec.rdsPasswordSecretName : 'rds-password-temp-' + schema.spec.projectName}"
                    key = r"${schema.spec.rdsPasswordSecretKey}"
                }
                
                dbSubnetGroupName = r"${has(schema.spec.rdsSubnetGroupName) && schema.spec.rdsSubnetGroupName != '' ? schema.spec.rdsSubnetGroupName : 'keycloak-subnet-group-' + schema.spec.projectName}"
                vpcSecurityGroupIDs = r"${has(schema.spec.rdsSecurityGroupIDs) && size(schema.spec.rdsSecurityGroupIDs) > 0 ? schema.spec.rdsSecurityGroupIDs : [rdsSecurityGroup.status.id]}"
                
                publiclyAccessible = True
                storageEncrypted = True
                backupRetentionPeriod = 0
                tags = _tagsTemplate(
                    r"keycloak-rds-${schema.spec.projectName}",
                    r"${schema.spec.projectName}"
                )
            }
        }
    }
    
    {
        id = "rdsInstanceManaged"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${schema.spec.rdsManageMasterUserPassword}" 
        ]
        template = {
            apiVersion = "rds.services.k8s.aws/v1alpha1"
            kind = "DBInstance"
            metadata = {
                name = r"keycloak-rds-${schema.spec.projectName}"
                namespace = "default"
                annotations = {
                    "services.k8s.aws/export-field-path" = r"status.masterUserSecret.secretARN"
                }
            }
            spec = {
                dbInstanceIdentifier = r"keycloak-rds-${schema.spec.projectName}"
                dbInstanceClass = r"${schema.spec.rdsInstanceClass}"
                engine = "postgres"
                engineVersion = r"${schema.spec.rdsEngineVersion}"
                allocatedStorage = r"${schema.spec.rdsAllocatedStorage}"
                dbName = r"${schema.spec.rdsDBName}"
                masterUsername = r"${schema.spec.rdsUsername}"
                
                manageMasterUserPassword = True
                
                dbSubnetGroupName = r"${has(schema.spec.rdsSubnetGroupName) && schema.spec.rdsSubnetGroupName != '' ? schema.spec.rdsSubnetGroupName : 'keycloak-subnet-group-' + schema.spec.projectName}"
                vpcSecurityGroupIDs = r"${has(schema.spec.rdsSecurityGroupIDs) && size(schema.spec.rdsSecurityGroupIDs) > 0 ? schema.spec.rdsSecurityGroupIDs : [rdsSecurityGroup.status.id]}"
                
                publiclyAccessible = True
                storageEncrypted = True
                backupRetentionPeriod = 0
                tags = _tagsTemplate(
                    r"keycloak-rds-${schema.spec.projectName}",
                    r"${schema.spec.projectName}"
                )
            }
        }
    }
    
    {
        id = "awsSecretStore"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${schema.spec.rdsManageMasterUserPassword}"
        ]
        template = {
            apiVersion = "external-secrets.io/v1"
            kind = "SecretStore"
            metadata = {
                name = r"aws-secretstore-${schema.spec.projectName}"
                namespace = "default"
            }
            spec = {
                provider = {
                    aws = {
                        service = "SecretsManager"
                        region = "us-east-1" 
                        auth = {
                            secretRef = {
                                accessKeyIDSecretRef = {
                                    name = "aws-credentials"
                                    key = "AWS_ACCESS_KEY_ID"
                                }
                                secretAccessKeySecretRef = {
                                    name = "aws-credentials"
                                    key = "AWS_SECRET_ACCESS_KEY"
                                }
                                sessionTokenSecretRef = {
                                    name = "aws-credentials"
                                    key = "AWS_SESSION_TOKEN"
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    
    {
        id = "rdsPasswordSyncedSecret"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${schema.spec.rdsManageMasterUserPassword}"
        ]
        template = {
            apiVersion = "v1"
            kind = "Secret"
            metadata = {
                name = r"rds-password-synced-${schema.spec.projectName}"
                namespace = "default"
                annotations = {
                    description = "Password synced from AWS Secrets Manager by External Secrets Operator"
                }
            }
            type = "Opaque"
           
        }
    }
    
    {
        id = "rdsPasswordExternalSecret"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${schema.spec.rdsManageMasterUserPassword}"
        ]
        template = {
            apiVersion = "external-secrets.io/v1"
            kind = "ExternalSecret"
            metadata = {
                name = r"rds-password-sync-${schema.spec.projectName}"
                namespace = "default"
            }
            spec = {
                refreshInterval = "1h"
                secretStoreRef = {
                    name = r"aws-secretstore-${schema.spec.projectName}"
                    kind = "SecretStore"
                }
                target = {
                    name = r"rds-password-synced-${schema.spec.projectName}"
                    creationPolicy = "Owner"  # Owner para que ESO gestione el Secret
                    deletionPolicy = "Retain"
                }
                dataFrom = [{
                    extract = {
                        key = r"${rdsInstanceManaged.status.masterUserSecret.secretARN}"
                    }
                }]
            }
        }
    }

    {
        id = "rdsSecret"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${!schema.spec.rdsManageMasterUserPassword}"
        ]
        template = {
            apiVersion = "v1"
            kind = "Secret"
            metadata = {
                name = r"rds-connection-${schema.spec.projectName}"
                namespace = "default"
            }
            stringData = {
                username = r"${schema.spec.rdsUsername}"
                password = r"${has(schema.spec.rdsPasswordSecretName) && schema.spec.rdsPasswordSecretName != '' ? schema.spec.rdsPasswordSecretName : schema.spec.rdsPassword}"
                endpoint = r"${rdsInstance.status.endpoint.address}"
                port = r"${string(rdsInstance.status.endpoint.port)}"
            }
        }
    }
    
    {
        id = "rdsSecretManaged"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${schema.spec.rdsManageMasterUserPassword}"
        ]
        template = {
            apiVersion = "v1"
            kind = "Secret"
            metadata = {
                name = r"rds-connection-${schema.spec.projectName}"
                namespace = "default"
            }
            stringData = {
                username = r"${schema.spec.rdsUsername}"
                password = "see-rds-password-synced-secret"
                endpoint = r"${rdsInstanceManaged.status.endpoint.address}"
                port = r"${string(rdsInstanceManaged.status.endpoint.port)}"
            }
        }
    }
    
    {
        id = "rdsService"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${!schema.spec.rdsManageMasterUserPassword}"
        ]
        template = {
            apiVersion = "v1"
            kind = "Service"
            metadata = {
                name = "postgres-service"
                namespace = "default"
            }
            spec = {
                type = "ExternalName"
                externalName = r"${rdsInstance.status.endpoint.address}"
                ports = [{
                    port = 5432
                    targetPort = 5432
                    protocol = "TCP"
                }]
            }
        }
    }
    
    {
        id = "rdsServiceManaged"
        includeWhen = [
            r"${!schema.spec.localTest}",
            r"${schema.spec.rdsManageMasterUserPassword}"
        ]
        template = {
            apiVersion = "v1"
            kind = "Service"
            metadata = {
                name = "postgres-service"
                namespace = "default"
            }
            spec = {
                type = "ExternalName"
                externalName = r"${rdsInstanceManaged.status.endpoint.address}"
                ports = [{
                    port = 5432
                    targetPort = 5432
                    protocol = "TCP"
                }]
            }
        }
    }

    {
      id = "keycloakDeployment"
      template = {
        apiVersion = "apps/v1"
        kind = "Deployment"
        metadata = {
          name = r"keycloak-${schema.spec.projectName}"
          namespace = "default"
        }
        spec = {
          replicas = r"${schema.spec.keycloakReplicas}"
          selector = {
            matchLabels = {
              app = "keycloak"
              project = r"${schema.spec.projectName}"
            }
          }
          template = {
            metadata = {
              labels = {
                app = "keycloak"
                project = r"${schema.spec.projectName}"
              }
            }
            spec = {
              containers = [{
                name = "keycloak"
                image = r"${schema.spec.keycloakImage}"
                args = [r"${schema.spec.keycloakMode}"]
                ports = [{
                  containerPort = 8080
                  name = "http"
                }]
                resources = {
                  requests = {
                    cpu = r"${schema.spec.resourceRequestsCpu}"
                    memory = r"${schema.spec.resourceRequestsMemory}"
                  }
                  limits = {
                    cpu = r"${schema.spec.resourceLimitsCpu}"
                    memory = r"${schema.spec.resourceLimitsMemory}"
                  }
                }
                # Health checks
                livenessProbe = {
                  httpGet = {
                    path = "/health/live"
                    port = 9000
                  }
                  initialDelaySeconds = 60
                  periodSeconds = 10
                  timeoutSeconds = 5
                  failureThreshold = 3
                }
                readinessProbe = {
                  httpGet = {
                    path = "/health/ready"
                    port = 9000
                  }
                  initialDelaySeconds = 30
                  periodSeconds = 5
                  timeoutSeconds = 3
                  failureThreshold = 3
                }
                env = [
                  {
                    name = "KEYCLOAK_ADMIN"
                    value = r"${schema.spec.keycloakAdminUser}"
                  }
                  {
                    name = "KEYCLOAK_ADMIN_PASSWORD"
                    valueFrom = {
                      secretKeyRef = {
                        name = r"${schema.spec.localTest ? 'postgres-secrets-' + schema.spec.projectName : (schema.spec.rdsManageMasterUserPassword ? 'rds-password-synced-' + schema.spec.projectName : (has(schema.spec.rdsPasswordSecretName) && schema.spec.rdsPasswordSecretName != '' ? schema.spec.rdsPasswordSecretName : 'rds-connection-' + schema.spec.projectName))}"
                        key = r"${schema.spec.localTest ? 'password' : (schema.spec.rdsManageMasterUserPassword ? 'password' : (has(schema.spec.rdsPasswordSecretName) && schema.spec.rdsPasswordSecretName != '' ? schema.spec.rdsPasswordSecretKey : 'password'))}"
                      }
                    }
                  }
                  {
                    name = "KC_DB"
                    value = "postgres"
                  }
                  {
                    name = "KC_DB_URL"
                    value = "jdbc:postgresql://postgres-service:5432/keycloak"
                  }
                  {
                    name = "KC_DB_USERNAME"
                    value = "keycloak"
                  }
                  {
                    name = "KC_DB_PASSWORD"
                    valueFrom = {
                      secretKeyRef = {
                        name = r"${schema.spec.localTest ? 'postgres-secrets-' + schema.spec.projectName : (schema.spec.rdsManageMasterUserPassword ? 'rds-password-synced-' + schema.spec.projectName : (has(schema.spec.rdsPasswordSecretName) && schema.spec.rdsPasswordSecretName != '' ? schema.spec.rdsPasswordSecretName : 'rds-connection-' + schema.spec.projectName))}"
                        key = r"${schema.spec.localTest ? 'password' : (schema.spec.rdsManageMasterUserPassword ? 'password' : (has(schema.spec.rdsPasswordSecretName) && schema.spec.rdsPasswordSecretName != '' ? schema.spec.rdsPasswordSecretKey : 'password'))}"
                      }
                    }
                  }
                  {
                    name = "KC_HOSTNAME"
                    value = r"${schema.spec.keycloakHostname}"
                  }
                  {
                    name = "KC_PROXY"
                    value = r"${schema.spec.kcProxy}"
                  }
                  {
                    name = "KC_HTTP_ENABLED"
                    value = r"${string(schema.spec.kcHttpEnabled)}"
                  }
                  {
                    name = "KC_HEALTH_ENABLED"
                    value = "true"
                  }
                ]
              }]
            }
          }
        }
      }
    }
    {
      id = "keycloakService"
      template = _buildServiceTemplate(
        r"keycloak-service-${schema.spec.projectName}",
        {
          app = "keycloak"
          project = r"${schema.spec.projectName}"
        },
        8080
      )
    }
    
  ]
}
